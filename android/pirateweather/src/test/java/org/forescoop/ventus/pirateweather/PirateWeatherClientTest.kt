package org.forescoop.ventus.pirateweather

import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.forescoop.ventus.data.provider.ForecastLocation
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class PirateWeatherClientTest {
    private val apiKey = "secret-key-123"
    private val bariloche = ForecastLocation(-41.13, -71.31, "Bariloche", "Río Negro", "Argentina", "America/Argentina/Salta")
    private val buenosAires = ForecastLocation(-34.6, -58.4, "Buenos Aires")
    private val forecast = RecordedResponseTest.fixtureText()

    private inner class FakeClient(
        cache: PirateWeatherCache = PirateWeatherCache(),
        clock: () -> Long = { 1_797_163_200_000L },
        private val cacheControl: String? = null,
        private val status: () -> Int = { 200 },
        usage: PirateWeatherUsage = PirateWeatherUsage(InMemoryPirateWeatherUsageStore(), clock = clock),
        private val remaining: () -> Int? = { null }
    ) : PirateWeatherClient(cache = cache, usage = usage, clock = clock, retryDelaysMillis = listOf(0, 0)) {
        val sent = mutableListOf<HttpUrl>()
        val keys = mutableListOf<String>()

        override suspend fun send(url: HttpUrl, apiKey: String): PirateWeatherResponse {
            sent.add(url)
            keys.add(apiKey)
            val code = status()
            return PirateWeatherResponse(code, if (code == 200) forecast else "Kong Error", cacheControl, remaining())
        }
    }

    private fun provider(client: PirateWeatherClient, key: String? = apiKey) =
        PirateWeatherForecastProvider({ key }, PirateWeatherRepository(client))

    private inline fun <reified T : Throwable> assertThrows(block: () -> Unit): T {
        try {
            block()
        } catch (e: Throwable) {
            if (e is T) return e
            fail("Unexpected $e")
        }
        fail("Expected ${T::class.simpleName}")
        throw AssertionError()
    }

    @Test
    fun forecastPassesTheKeyOnlyToTheHeader() = runBlocking {
        val client = FakeClient()
        val spot = provider(client).forecast(bariloche, listOf("pirateweather"))
        assertEquals("Bariloche", spot.spotName)
        assertEquals("Argentina", spot.country)
        assertEquals(9.7, spot.forecasts.first().info!!.windSpeed("0")!!, 0.0)
        assertEquals(
            listOf("https://api.pirateweather.net/forecast/key/-41.1300,-71.3100?units=si&exclude=currently%2Cminutely%2Cdaily%2Calerts&extend=hourly"),
            client.sent.map { it.toString() }
        )
        assertEquals(listOf(apiKey), client.keys)
        client.sent.forEach { assertFalse(apiKey in it.toString()) }
    }

    @Test
    fun sendsTheApiKeyHeader() = runBlocking {
        val requests = mutableListOf<Request>()
        val http = OkHttpClient.Builder().addInterceptor { chain ->
            requests.add(chain.request())
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .header("Cache-Control", "public, max-age=900")
                .header("Ratelimit-Remaining", "8123")
                .body("{}".toResponseBody("application/json".toMediaType())).build()
        }.build()
        val client = PirateWeatherClient(http, PirateWeatherCache(), retryDelaysMillis = emptyList())
        val response = client.fetch(PirateWeatherTranslator.forecastUrl(-41.13, -71.31), apiKey)
        assertEquals("public, max-age=900", response.cacheControl)
        assertEquals(8123, response.remaining)
        val request = requests.single()
        assertEquals(apiKey, request.header("apikey"))
        assertEquals("gzip,deflate", request.header("Accept-Encoding"))
        assertFalse(apiKey in request.url.toString())
    }

    @Test
    fun theResponseFillsNameCountryAndTimeZone() = runBlocking {
        val spot = provider(FakeClient()).forecast(ForecastLocation(-41.13, -71.31))
        assertEquals("San Carlos de Bariloche", spot.spotName)
        assertEquals("Argentina", spot.country)
        assertEquals("America/Argentina/Salta", spot.tz)
        assertEquals(-3, spot.gmtHourOffset)
    }

    @Test
    fun missingKeyNeverCallsTheNetwork() {
        listOf(null, "", "  ").forEach { key ->
            val client = FakeClient()
            assertThrows<PirateWeatherMissingKeyException> { runBlocking { provider(client, key).forecast(bariloche) } }
            assertTrue(client.sent.isEmpty())
        }
    }

    @Test
    fun rejectedKeyIsNotRetried() {
        val client = FakeClient(status = { 401 })
        val error = assertThrows<PirateWeatherException> { runBlocking { provider(client).forecast(bariloche) } }
        assertEquals(401, error.statusCode)
        assertEquals(1, client.sent.size)
    }

    @Test
    fun forbiddenIsNotRetried() {
        val client = FakeClient(status = { 403 })
        val error = assertThrows<PirateWeatherException> { runBlocking { provider(client).forecast(bariloche) } }
        assertEquals(403, error.statusCode)
        assertEquals(1, client.sent.size)
    }

    @Test
    fun quotaExhaustedStopsTheNetworkForTheDay() = runBlocking {
        var now = 1_797_163_200_000L
        val usage = PirateWeatherUsage(InMemoryPirateWeatherUsageStore()) { now }
        val client = FakeClient(clock = { now }, usage = usage, status = { 429 })
        assertThrows<PirateWeatherMonthlyLimitException> { runBlocking { provider(client).forecast(bariloche) } }
        assertEquals(1, client.sent.size)
        assertEquals(0, usage.remainingFromServer)
        assertThrows<PirateWeatherMonthlyLimitException> { runBlocking { provider(client).forecast(bariloche) } }
        assertEquals(1, client.sent.size)
        now += 24 * 3_600_000L
        val nextDay = FakeClient(clock = { now }, usage = usage)
        provider(nextDay).forecast(bariloche)
        assertEquals(1, nextDay.sent.size)
    }

    @Test
    fun retriesServerErrorsButNotBadRequests() {
        var attempts = 0
        val flaky = FakeClient(status = { if (++attempts < 3) 503 else 200 })
        runBlocking { provider(flaky).forecast(bariloche) }
        assertEquals(3, flaky.sent.size)
        val bad = FakeClient(status = { 400 })
        val error = assertThrows<PirateWeatherException> { runBlocking { provider(bad).forecast(bariloche) } }
        assertEquals(400, error.statusCode)
        assertEquals(1, bad.sent.size)
    }

    @Test
    fun givesUpAfterTheLastRetry() {
        val client = FakeClient(status = { 502 })
        val error = assertThrows<PirateWeatherException> { runBlocking { provider(client).forecast(bariloche) } }
        assertEquals(502, error.statusCode)
        assertEquals(3, client.sent.size)
    }

    @Test
    fun cachesForecastsForAtLeastAnHour() = runBlocking {
        var now = 1_797_163_200_000L
        val client = FakeClient(cache = PirateWeatherCache(), clock = { now }, cacheControl = "public, max-age=900")
        provider(client).forecast(bariloche)
        now += 59 * 60_000L
        provider(client).forecast(bariloche)
        assertEquals(1, client.sent.size)
        provider(client).forecast(ForecastLocation(-41.13004, -71.30998, "Bariloche"))
        assertEquals(1, client.sent.size)
        now += 2 * 60_000L
        provider(client).forecast(bariloche)
        assertEquals(2, client.sent.size)
    }

    @Test
    fun countsEverySentRequestButNotCacheHits() = runBlocking {
        val client = FakeClient(remaining = { 8_123 })
        provider(client).forecast(bariloche)
        assertEquals(1, client.usage.callsThisMonth)
        provider(client).forecast(bariloche)
        assertEquals(1, client.usage.callsThisMonth)
        assertEquals(1, client.sent.size)
        assertEquals(9_000, client.usage.monthlyLimit)
        assertEquals(8_123, client.usage.remainingFromServer)
        val provider = provider(client)
        assertEquals(1, provider.callsThisMonth)
        assertEquals(9_000, provider.monthlyLimit)
        assertEquals(8_123, provider.remainingFromServer)
    }

    @Test
    fun retriesAndRejectionsAreCounted() {
        var attempts = 0
        val usage = PirateWeatherUsage(InMemoryPirateWeatherUsageStore(), clock = { 1_797_163_200_000L })
        runBlocking { provider(FakeClient(usage = usage, status = { if (++attempts < 3) 503 else 200 })).forecast(bariloche) }
        assertEquals(3, usage.callsThisMonth)
        assertThrows<PirateWeatherException> { runBlocking { provider(FakeClient(usage = usage, status = { 401 })).forecast(bariloche) } }
        assertEquals(4, usage.callsThisMonth)
    }

    @Test
    fun theMonthlyLimitStopsTheNetwork() = runBlocking {
        val clock = { 1_797_163_200_000L }
        val client = FakeClient(clock = clock, usage = PirateWeatherUsage(InMemoryPirateWeatherUsageStore(), 1, clock))
        provider(client).forecast(bariloche)
        assertEquals(1, client.usage.callsThisMonth)
        assertThrows<PirateWeatherMonthlyLimitException> { runBlocking { provider(client).forecast(buenosAires) } }
        assertEquals(1, client.sent.size)
        assertEquals(1, client.usage.callsThisMonth)
        provider(client).forecast(bariloche)
        assertEquals(1, client.sent.size)
    }

    @Test
    fun theCountResetsWhenTheMonthChanges() = runBlocking {
        var now = 1_798_761_540_000L
        val usage = PirateWeatherUsage(InMemoryPirateWeatherUsageStore(), 1) { now }
        val client = FakeClient(clock = { now }, usage = usage)
        provider(client).forecast(bariloche)
        assertEquals(1, usage.callsThisMonth)
        now = 1_798_761_600_000L
        assertEquals(0, usage.callsThisMonth)
        provider(client).forecast(buenosAires)
        assertEquals(1, usage.callsThisMonth)
        assertEquals("2026-12", PirateWeatherUsage.month(1_798_761_540_000L))
        assertEquals("2027-01", PirateWeatherUsage.month(1_798_761_600_000L))
    }

    @Test
    fun serverRemainingZeroOnlyStopsThatKey() = runBlocking {
        val usage = PirateWeatherUsage(InMemoryPirateWeatherUsageStore()) { 1_797_163_200_000L }
        val client = FakeClient(usage = usage, remaining = { 0 })
        provider(client).forecast(bariloche)
        assertEquals(0, usage.remainingFromServer)
        assertThrows<PirateWeatherMonthlyLimitException> { runBlocking { provider(client).forecast(buenosAires) } }
        assertEquals(1, client.sent.size)
        val other = FakeClient(usage = usage, remaining = { 41 })
        provider(other, "another-key").forecast(buenosAires)
        assertEquals(41, usage.remainingFromServer)
        assertEquals(1, other.sent.size)
    }

    @Test
    fun fingerprintNeverContainsTheKey() {
        listOf(apiKey, "abc", "0123456789abcdef", "0123456789abcdef0123456789abcdef").forEach { key ->
            val fingerprint = PirateWeatherUsage.fingerprint(key)
            assertEquals(16, fingerprint.length)
            assertFalse(fingerprint == key)
            assertFalse(key in fingerprint)
            assertTrue(fingerprint.all { it in "0123456789abcdef" })
        }
        assertEquals("ba7816bf8f01cfea", PirateWeatherUsage.fingerprint("abc"))
        val store = InMemoryPirateWeatherUsageStore()
        val client = FakeClient(usage = PirateWeatherUsage(store), remaining = { 9 })
        runBlocking { provider(client).forecast(bariloche) }
        assertTrue(store.entries().isNotEmpty())
        store.entries().forEach { (key, value) ->
            assertFalse(apiKey in key)
            assertFalse(apiKey in value.toString())
        }
    }

    @Test
    fun forecastLifetimeIsClamped() {
        val now = 1_797_163_200_000L
        assertEquals(now + 60 * 60_000L, PirateWeatherCache.forecastExpiry(null, now))
        assertEquals(now + 60 * 60_000L, PirateWeatherCache.forecastExpiry(60_000L, now))
        assertEquals(now + 2 * 3_600_000L, PirateWeatherCache.forecastExpiry(2 * 3_600_000L, now))
        assertEquals(now + 6 * 3_600_000L, PirateWeatherCache.forecastExpiry(30 * 24 * 3_600_000L, now))
    }

    @Test
    fun expiredForecastsAreDropped() {
        val cache = PirateWeatherCache()
        val now = 1_797_163_200_000L
        cache.storeForecast("u", "a", null, now)
        assertEquals("a", cache.forecast("u", now + 60_000L))
        assertNull(cache.forecast("u", now + 3_600_000L + 1))
    }

    @Test
    fun parsesMaxAge() {
        assertEquals(900_000L, PirateWeatherCache.maxAgeMillis("public, max-age=900"))
        assertEquals(60_000L, PirateWeatherCache.maxAgeMillis("Max-Age=\"60\""))
        assertNull(PirateWeatherCache.maxAgeMillis("no-cache"))
        assertNull(PirateWeatherCache.maxAgeMillis("max-age=soon"))
        assertNull(PirateWeatherCache.maxAgeMillis(null))
    }

    @Test
    fun brokenResponses() {
        assertThrows<PirateWeatherException> { PirateWeatherClient.parseObject("not json") }
        assertThrows<PirateWeatherException> { PirateWeatherClient.parseObject("[]") }
        val error = assertThrows<PirateWeatherException> { PirateWeatherClient.parseObject("null") }
        assertNull(error.statusCode)
        val client = object : PirateWeatherClient(cache = PirateWeatherCache(), retryDelaysMillis = emptyList()) {
            override suspend fun send(url: HttpUrl, apiKey: String) = PirateWeatherResponse(200, """{"hourly":{"data":[]}}""")
        }
        assertThrows<PirateWeatherException> { runBlocking { provider(client).forecast(bariloche) } }
        assertThrows<IllegalArgumentException> { runBlocking { provider(client).forecast(ForecastLocation(120.0, 0.0)) } }
    }

    @Test
    fun describesItsModel() {
        val provider = PirateWeatherForecastProvider({ null })
        assertEquals("pirateweather", provider.id)
        assertEquals("Pirate Weather", provider.name)
        assertEquals("PW", provider.shortName)
        assertEquals(listOf("pirateweather"), provider.models.map { it.id })
        assertEquals("Pirate Weather", provider.models.first().provider)
        assertEquals(listOf("pirateweather"), provider.defaultModelIds)
        assertTrue(provider.requiresApiKey)
        assertFalse(provider.isMixable)
        assertEquals(PirateWeatherForecastProvider.API_KEY_URL, provider.apiKeyUrl)
        assertEquals("Pirate Weather", provider.logo?.title)
        assertEquals(PirateWeatherForecastProvider.ATTRIBUTION_URL, provider.logo?.link)
        assertEquals("pirateweather", PirateWeatherForecastProvider.ID)
        assertEquals("Data from Pirate Weather", PirateWeatherForecastProvider.ATTRIBUTION)
        assertEquals("https://pirateweather.net", PirateWeatherForecastProvider.ATTRIBUTION_URL)
        assertEquals("https://pirate-weather.apiable.io/products/weatherdata/plans", PirateWeatherForecastProvider.API_KEY_URL)
        assertTrue(runCatching { runBlocking { provider.searchPlaces("Bariloche", "es") } }.exceptionOrNull() is PirateWeatherException)
    }

    @Test
    fun everyModelHasASummaryInEveryLanguage() {
        listOf("en", "es", "de", "fr", "pt").forEach { language ->
            PirateWeatherModel.catalog.forEach { assertTrue("$language ${it.id}", PirateWeatherModel.summaries[language]?.get(it.id) != null) }
        }
        assertEquals(PirateWeatherModel.summary("pirateweather", "en"), PirateWeatherModel.summary("pirateweather", "ja"))
    }
}
