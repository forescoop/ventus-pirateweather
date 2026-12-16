package org.forescoop.ventus.pirateweather

import com.google.gson.JsonObject
import com.google.gson.JsonParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class RecordedResponseTest {
    companion object {
        fun fixtureText(name: String = "pirateweather-forecast-bariloche.json"): String = File("../../Fixtures/$name").readText()
    }

    private fun response(): JsonObject = JsonParser.parseString(fixtureText()).asJsonObject

    private fun translate(timeZone: String? = "America/Argentina/Salta"): JsonObject =
        PirateWeatherTranslator.spotForecastJson(response(), latitude = -41.13, longitude = -71.31, timeZone = timeZone)!!

    private fun series(json: JsonObject, key: String): JsonObject =
        json.getAsJsonObject("forecast").getAsJsonObject("pirateweather").getAsJsonObject(key) ?: JsonObject()

    private fun value(json: JsonObject, key: String, hour: Int): Double? =
        series(json, key).get(hour.toString())?.asDouble

    @Test
    fun timestampsBecomeHourOffsetsFromTheFirstHour() {
        val json = translate()
        val info = json.getAsJsonObject("forecast").getAsJsonObject("pirateweather")
        assertEquals(1_797_163_200L, info.get("initstamp").asLong)
        assertEquals("Pirate Weather", info.get("model_name").asString)
        assertEquals((0 until 24).filter { it != 7 }.map { it.toString() }.toSet(), series(json, "WINDSPD").keySet())
        assertEquals(24, series(json, "TMP").size())
        assertEquals(0, json.getAsJsonArray("models").size())
    }

    @Test
    fun windIsConvertedFromMetersPerSecondToKnots() {
        val json = translate()
        assertEquals(9.7, value(json, "WINDSPD", 0)!!, 0.0)
        assertEquals(19.4, value(json, "WINDSPD", 2)!!, 0.0)
        assertEquals(0.0, value(json, "WINDSPD", 5)!!, 0.0)
        assertEquals(22.5, value(json, "WINDSPD", 23)!!, 0.0)
        assertEquals(18.3, value(json, "GUST", 0)!!, 0.0)
        assertEquals(33.6, value(json, "GUST", 2)!!, 0.0)
    }

    @Test
    fun otherUnitsPassThroughOrBecomePercentages() {
        val json = translate()
        assertEquals(14.2, value(json, "TMP", 0)!!, 0.0)
        assertEquals(10.0, value(json, "TMPE", 23)!!, 0.0)
        assertEquals(359.0, value(json, "WINDDIR", 2)!!, 0.0)
        assertEquals(4.0, value(json, "WINDDIR", 3)!!, 0.0)
        assertEquals("N", series(json, "WINDIRNAME").get("2").asString)
        assertEquals("W", series(json, "WINDIRNAME").get("0").asString)
        assertEquals(5.0, value(json, "TCDC", 0)!!, 0.0)
        assertEquals(10.0, value(json, "TCDC", 1)!!, 0.0)
        assertEquals(100.0, value(json, "TCDC", 10)!!, 0.0)
        assertEquals(44.0, value(json, "RH", 0)!!, 0.0)
        assertEquals(1012.3, value(json, "SLP", 0)!!, 0.0)
    }

    @Test
    fun missingValuesStayMissing() {
        val json = translate()
        assertNull(series(json, "WINDSPD").get("7"))
        assertNull(series(json, "GUST").get("7"))
        assertNotNull(series(json, "WINDDIR").get("7"))
        assertNull(series(json, "GUST").get("1"))
        assertNull(series(json, "TCDC").get("2"))
        assertNull(series(json, "RH").get("2"))
        assertNull(series(json, "SLP").get("3"))
        assertNull(series(json, "APCP1").get("5"))
        assertNull(series(json, "APCP1").get("0"))
        assertEquals(0, series(json, "LCDC").size())
        assertEquals(0, series(json, "FLHGT").size())
    }

    @Test
    fun precipitationCoversTheFollowingHour() {
        val json = translate()
        assertEquals(0.0, value(json, "APCP1", 1)!!, 0.0)
        assertEquals(0.4, value(json, "APCP1", 11)!!, 0.0)
        assertEquals(2.5, value(json, "APCP1", 13)!!, 0.0)
        assertEquals(3.0, value(json, "APCP1", 15)!!, 0.0)
        assertEquals(0.0, value(json, "APCP1", 24)!!, 0.0)
        assertEquals(23, series(json, "APCP1").size())
    }

    @Test
    fun locationTimeZoneAndSun() {
        val json = translate()
        assertEquals("America/Argentina/Salta", json.get("tz").asString)
        assertEquals(-3, json.get("gmt_hour_offset").asInt)
        assertEquals(-41.13, json.get("lat").asDouble, 0.0)
        assertEquals(-71.31, json.get("lon").asDouble, 0.0)
        assertEquals(790, json.get("alt").asInt)
        assertEquals("San Carlos de Bariloche", json.get("spotname").asString)
        assertEquals("Argentina", json.get("country").asString)
        assertEquals("06:06", json.get("sunrise").asString)
        assertEquals("21:13", json.get("sunset").asString)
    }

    @Test
    fun theResponseTimeZoneIsUsedWhenTheLocationHasNone() {
        val json = translate(timeZone = null)
        assertEquals("America/Argentina/Salta", json.get("tz").asString)
        assertEquals(-3, json.get("gmt_hour_offset").asInt)
    }

    @Test
    fun unknownTimeZoneFallsBackToTheOffsetThenLongitude() {
        val response = response().apply { addProperty("timezone", "Nowhere/Unknown") }
        val withOffset = PirateWeatherTranslator.spotForecastJson(response)!!
        assertNull(withOffset.get("tz"))
        assertEquals(-3, withOffset.get("gmt_hour_offset").asInt)
        response.remove("offset")
        val withoutOffset = PirateWeatherTranslator.spotForecastJson(response)!!
        assertEquals(-5, withoutOffset.get("gmt_hour_offset").asInt)
        assertEquals(-41.13, withoutOffset.get("lat").asDouble, 0.0)
    }

    @Test
    fun translatesIntoASpotForecast() {
        val spot = PirateWeatherRepository.spotForecast(translate())
        val forecast = spot.forecasts.first().info!!
        assertEquals(9.7, forecast.windSpeed("0")!!, 0.0)
        assertEquals(2.5, forecast.precipitation1("13")!!, 0.0)
    }

    @Test
    fun emptyOrBrokenResponses() {
        fun parse(text: String) = JsonParser.parseString(text).asJsonObject
        assertNull(PirateWeatherTranslator.spotForecastJson(JsonObject()))
        assertNull(PirateWeatherTranslator.spotForecastJson(parse("""{"hourly":{"data":[]}}""")))
        assertNull(PirateWeatherTranslator.spotForecastJson(parse("""{"hourly":{"data":[{"time":"soon","windSpeed":3.0}]}}""")))
        assertNull(PirateWeatherTranslator.spotForecastJson(parse("""{"hourly":{"data":[{"time":1797163200,"temperature":3.0}]}}""")))
        assertNull(PirateWeatherTranslator.spotForecastJson(parse("""{"hourly":{"data":[{"time":1797163200,"windSpeed":-999}]}}""")))
    }

    @Test
    fun urls() {
        assertEquals(
            "https://api.pirateweather.net/forecast/key/-41.1300,-71.3100?units=si&exclude=currently%2Cminutely%2Cdaily%2Calerts&extend=hourly",
            PirateWeatherTranslator.forecastUrl(-41.13004, -71.31).toString()
        )
        assertTrue(runCatching { PirateWeatherTranslator.forecastUrl(91.0, 0.0) }.isFailure)
        assertTrue(runCatching { PirateWeatherTranslator.forecastUrl(Double.NaN, 0.0) }.isFailure)
    }
}
