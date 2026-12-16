package org.forescoop.ventus.pirateweather

import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException
import java.io.InterruptedIOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

open class PirateWeatherException(val statusCode: Int?, message: String) : IOException(message)

class PirateWeatherMissingKeyException : PirateWeatherException(null, "No Pirate Weather API key")

data class PirateWeatherResponse(val code: Int, val body: String, val cacheControl: String? = null, val remaining: Int? = null)

class PirateWeatherCache {
    data class Entry(val body: String, val expiresMillis: Long)

    private val forecasts = ConcurrentHashMap<String, Entry>()

    fun forecast(url: String, now: Long): String? {
        val entry = forecasts[url] ?: return null
        if (entry.expiresMillis <= now) {
            forecasts.remove(url, entry)
            return null
        }
        return entry.body
    }

    fun storeForecast(url: String, body: String, maxAgeMillis: Long?, now: Long) {
        forecasts.entries.removeIf { it.value.expiresMillis <= now }
        forecasts[url] = Entry(body, forecastExpiry(maxAgeMillis, now))
    }

    fun clear() {
        forecasts.clear()
    }

    companion object {
        const val MINIMUM_FORECAST_LIFETIME_MILLIS = 60 * 60 * 1000L
        const val MAXIMUM_FORECAST_LIFETIME_MILLIS = 6 * 3600 * 1000L

        val shared = PirateWeatherCache()

        fun forecastExpiry(maxAgeMillis: Long?, now: Long): Long =
            now + (maxAgeMillis ?: 0L).coerceIn(MINIMUM_FORECAST_LIFETIME_MILLIS, MAXIMUM_FORECAST_LIFETIME_MILLIS)

        fun maxAgeMillis(cacheControl: String?): Long? {
            cacheControl ?: return null
            for (directive in cacheControl.split(",")) {
                val parts = directive.split("=", limit = 2).map { it.trim() }
                if (parts.size == 2 && parts[0].equals("max-age", ignoreCase = true)) {
                    val seconds = parts[1].trim('"').toLongOrNull() ?: return null
                    return if (seconds >= 0) seconds * 1000 else null
                }
            }
            return null
        }
    }
}

open class PirateWeatherClient(
    private val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .build(),
    private val cache: PirateWeatherCache = PirateWeatherCache.shared,
    val usage: PirateWeatherUsage = PirateWeatherUsage(),
    private val clock: () -> Long = System::currentTimeMillis,
    private val retryDelaysMillis: List<Long> = listOf(1_000, 3_000)
) {
    suspend fun forecast(latitude: Double, longitude: Double, apiKey: String): JsonObject {
        val url = PirateWeatherTranslator.forecastUrl(latitude, longitude)
        val key = url.toString()
        cache.forecast(key, clock())?.let { return parseObject(it) }
        val response = fetch(url, apiKey)
        val json = parseObject(response.body)
        cache.storeForecast(key, response.body, PirateWeatherCache.maxAgeMillis(response.cacheControl), clock())
        return json
    }

    suspend fun fetch(url: HttpUrl, apiKey: String): PirateWeatherResponse {
        val fingerprint = PirateWeatherUsage.fingerprint(apiKey)
        return retrying {
            usage.reserveCall(fingerprint)
            val response = send(url, apiKey)
            response.remaining?.let { usage.recordRemaining(it, fingerprint) }
            if (response.code == 429) {
                usage.recordRemaining(0, fingerprint)
                throw PirateWeatherMonthlyLimitException()
            }
            if (response.code !in 200..299) throw PirateWeatherException(response.code, message(response.code))
            response
        }
    }

    private suspend fun retrying(operation: suspend () -> PirateWeatherResponse): PirateWeatherResponse {
        var attempt = 0
        while (true) {
            try {
                return operation()
            } catch (e: PirateWeatherMonthlyLimitException) {
                throw e
            } catch (e: PirateWeatherException) {
                if (!isRetryable(e.statusCode) || attempt >= retryDelaysMillis.size) throw e
            } catch (e: InterruptedIOException) {
                if (attempt >= retryDelaysMillis.size) throw e
            }
            delay(retryDelaysMillis[attempt++])
        }
    }

    protected open suspend fun send(url: HttpUrl, apiKey: String): PirateWeatherResponse = withContext(Dispatchers.IO) {
        val request = Request.Builder().url(url)
            .header("apikey", apiKey)
            .header("Accept-Encoding", "gzip,deflate")
            .header("Accept", "application/json")
            .build()
        http.newCall(request).execute().use { response ->
            PirateWeatherResponse(
                response.code, response.body?.string().orEmpty(), response.header("Cache-Control"),
                response.header("Ratelimit-Remaining")?.trim()?.toIntOrNull()
            )
        }
    }

    companion object {
        fun isRetryable(statusCode: Int?): Boolean = statusCode in 500..599

        fun message(statusCode: Int): String = when (statusCode) {
            401 -> "Pirate Weather rejected the API key"
            403 -> "Pirate Weather refused the request"
            else -> "HTTP $statusCode"
        }

        fun parseObject(body: String): JsonObject {
            val element: JsonElement = runCatching { JsonParser.parseString(body) }.getOrNull()
                ?: throw PirateWeatherException(null, "Invalid response")
            if (!element.isJsonObject) throw PirateWeatherException(null, "Invalid response")
            return element.asJsonObject
        }
    }
}
