package org.forescoop.ventus.pirateweather

import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonPrimitive
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.forescoop.ventus.data.model.TypeOfWeather
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.Locale
import kotlin.math.acos
import kotlin.math.asin
import kotlin.math.atan
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.math.tan

object PirateWeatherTranslator {
    const val BASE_URL = "https://api.pirateweather.net"
    const val KEY_PLACEHOLDER = "key"
    const val METERS_PER_SECOND_TO_KNOTS = 3600.0 / 1852.0
    const val MISSING_VALUE = -999.0

    private val compass = listOf("N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW")

    private fun coordinate(value: Double) = String.format(Locale.US, "%.4f", value)

    fun coordinateKey(latitude: Double, longitude: Double): String = "${coordinate(latitude)},${coordinate(longitude)}"

    fun forecastUrl(latitude: Double, longitude: Double): HttpUrl {
        require(latitude.isFinite() && longitude.isFinite() && latitude in -90.0..90.0 && longitude in -180.0..180.0) { "Invalid coordinate" }
        return BASE_URL.toHttpUrl().newBuilder()
            .addPathSegment("forecast")
            .addPathSegment(KEY_PLACEHOLDER)
            .addPathSegment(coordinateKey(latitude, longitude))
            .addQueryParameter("units", "si")
            .addQueryParameter("exclude", "currently,minutely,daily,alerts")
            .addQueryParameter("extend", "hourly")
            .build()
    }

    fun spotForecastJson(
        response: JsonObject,
        spotId: String = "0",
        name: String? = null,
        country: String? = null,
        latitude: Double? = null,
        longitude: Double? = null,
        timeZone: String? = null,
    ): JsonObject? {
        val hourly = response.obj("hourly")?.get("data")?.takeIf { it.isJsonArray }?.asJsonArray ?: JsonArray()
        val steps = hourly.mapNotNull { element ->
            val item = element.takeIf { it.isJsonObject }?.asJsonObject ?: return@mapNotNull null
            val time = measured(item.get("time"))?.toLong() ?: return@mapNotNull null
            time to item
        }
        val start = steps.firstOrNull()?.first ?: return null
        val model = PirateWeatherModel.catalog.first()
        val fields = linkedMapOf<String, JsonObject>()
        fun set(type: TypeOfWeather, hour: Long, value: JsonPrimitive) {
            fields.getOrPut(type.name) { JsonObject() }.add(hour.toString(), value)
        }
        for ((time, item) in steps) {
            val hour = (time - start) / 3600
            if (hour < 0) continue
            measured(item.get("windSpeed"))?.takeIf { it >= 0 }?.let { set(TypeOfWeather.WINDSPD, hour, JsonPrimitive(knots(it))) }
            measured(item.get("windGust"))?.takeIf { it >= 0 }?.let { set(TypeOfWeather.GUST, hour, JsonPrimitive(knots(it))) }
            measured(item.get("windBearing"))?.let {
                set(TypeOfWeather.WINDDIR, hour, JsonPrimitive(it))
                set(TypeOfWeather.WINDIRNAME, hour, JsonPrimitive(directionName(it)))
            }
            measured(item.get("temperature"))?.let {
                set(TypeOfWeather.TMP, hour, JsonPrimitive(it))
                set(TypeOfWeather.TMPE, hour, JsonPrimitive(it))
            }
            measured(item.get("cloudCover"))?.takeIf { it >= 0 }?.let { set(TypeOfWeather.TCDC, hour, JsonPrimitive((it * 100).roundToInt())) }
            measured(item.get("humidity"))?.takeIf { it >= 0 }?.let { set(TypeOfWeather.RH, hour, JsonPrimitive((it * 100).roundToInt())) }
            measured(item.get("pressure"))?.takeIf { it > 0 }?.let { set(TypeOfWeather.SLP, hour, JsonPrimitive(it)) }
            measured(item.get("precipIntensity"))?.takeIf { it >= 0 }?.let { set(TypeOfWeather.APCP1, hour + 1, JsonPrimitive(it)) }
        }
        val wind = fields[TypeOfWeather.WINDSPD.name]
        if (wind == null || wind.size() == 0) return null
        val info = JsonObject().apply {
            addProperty("initstamp", start)
            addProperty("model_name", model.name)
            fields.forEach { (key, value) -> add(key, value) }
        }
        val flags = response.obj("flags")
        val lat = latitude ?: measured(response.get("latitude")) ?: 0.0
        val lon = longitude ?: measured(response.get("longitude")) ?: 0.0
        val zoneName = timeZone ?: response.string("timezone")
        val zone = zoneName?.let { runCatching { ZoneId.of(it) }.getOrNull() }
        val startInstant = Instant.ofEpochSecond(start)
        val offsetSeconds = zone?.rules?.getOffset(startInstant)?.totalSeconds
            ?: measured(response.get("offset"))?.let { (it * 3600).roundToInt() }
            ?: ((lon / 15).roundToInt() * 3600)
        return JsonObject().apply {
            addProperty("id_spot", spotId)
            addProperty("spotname", name ?: flags?.string("nearestCity").orEmpty())
            addProperty("country", country ?: flags?.string("nearestCountry").orEmpty())
            addProperty("lat", lat)
            addProperty("lon", lon)
            addProperty("alt", (measured(response.get("elevation")) ?: 0.0).roundToInt())
            addProperty("gmt_hour_offset", offsetSeconds / 3600)
            add("models", JsonArray().apply { model.id.toIntOrNull()?.let { add(it) } })
            add("forecast", JsonObject().apply { add(model.id, info) })
            if (zone != null) addProperty("tz", zoneName)
            sunTime(true, startInstant, lat, lon, offsetSeconds)?.let { addProperty("sunrise", it) }
            sunTime(false, startInstant, lat, lon, offsetSeconds)?.let { addProperty("sunset", it) }
        }
    }

    internal fun measured(value: JsonElement?): Double? = number(value)?.takeIf { it != MISSING_VALUE }

    internal fun knots(metersPerSecond: Double): Double = (metersPerSecond * METERS_PER_SECOND_TO_KNOTS * 10).roundToLong() / 10.0

    internal fun sunTime(rising: Boolean, instant: Instant, latitude: Double, longitude: Double, offsetSeconds: Int): String? {
        val day = instant.atOffset(ZoneOffset.ofTotalSeconds(offsetSeconds)).dayOfYear
        val radians = Math.PI / 180
        val longitudeHour = longitude / 15
        val t = day + ((if (rising) 6 else 18) - longitudeHour) / 24
        val anomaly = 0.9856 * t - 3.289
        var trueLongitude = anomaly + 1.916 * sin(anomaly * radians) + 0.020 * sin(2 * anomaly * radians) + 282.634
        trueLongitude = ((trueLongitude % 360) + 360) % 360
        var ascension = atan(0.91764 * tan(trueLongitude * radians)) / radians
        ascension = ((ascension % 360) + 360) % 360
        ascension += (floor(trueLongitude / 90) - floor(ascension / 90)) * 90
        ascension /= 15
        val sinDeclination = 0.39782 * sin(trueLongitude * radians)
        val cosDeclination = cos(asin(sinDeclination))
        val cosHour = (cos(90.833 * radians) - sinDeclination * sin(latitude * radians)) / (cosDeclination * cos(latitude * radians))
        if (cosHour < -1 || cosHour > 1) return null
        val hourAngle = (if (rising) 360 - acos(cosHour) / radians else acos(cosHour) / radians) / 15
        val local = hourAngle + ascension - 0.06571 * t - 6.622
        val universal = local - longitudeHour
        val minutes = Math.round(universal * 60 + offsetSeconds / 60.0).toInt()
        val wrapped = ((minutes % 1440) + 1440) % 1440
        return String.format(Locale.US, "%02d:%02d", wrapped / 60, wrapped % 60)
    }

    fun directionName(degrees: Double): String {
        val normalized = ((degrees % 360) + 360) % 360
        return compass[(normalized / 22.5).roundToInt() % compass.size]
    }

    fun number(value: JsonElement?): Double? {
        if (value == null || !value.isJsonPrimitive || !value.asJsonPrimitive.isNumber) return null
        return value.asDouble.takeIf { it.isFinite() }
    }

    private fun JsonObject.obj(key: String): JsonObject? = get(key)?.takeIf { it.isJsonObject }?.asJsonObject
    private fun JsonObject.string(key: String): String? = get(key)?.takeIf { it.isJsonPrimitive }?.asString
}
