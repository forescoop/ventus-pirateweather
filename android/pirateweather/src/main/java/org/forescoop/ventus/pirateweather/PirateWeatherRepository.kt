package org.forescoop.ventus.pirateweather

import com.google.gson.Gson
import com.google.gson.GsonBuilder
import com.google.gson.JsonObject
import org.forescoop.ventus.data.location.ForecastLocations
import org.forescoop.ventus.data.model.Forecast
import org.forescoop.ventus.data.model.ForecastDeserializer
import org.forescoop.ventus.data.model.SpotForecast
import org.forescoop.ventus.data.model.SpotForecastDeserializer
import org.forescoop.ventus.data.model.TimeWeather
import org.forescoop.ventus.data.model.TimeWeatherDeserializer

class PirateWeatherRepository(private val client: PirateWeatherClient = PirateWeatherClient()) {

    val usage: PirateWeatherUsage get() = client.usage

    suspend fun forecast(
        apiKey: String?,
        latitude: Double,
        longitude: Double,
        name: String? = null,
        country: String? = null,
        spotId: String? = null,
        timeZone: String? = null
    ): SpotForecast {
        val key = apiKey?.trim()?.takeIf { it.isNotEmpty() } ?: throw PirateWeatherMissingKeyException()
        val response = client.forecast(latitude, longitude, key)
        val json = PirateWeatherTranslator.spotForecastJson(
            response,
            spotId ?: ForecastLocations.coordinateId(latitude, longitude),
            name?.takeIf { it.isNotEmpty() },
            country,
            latitude,
            longitude,
            timeZone
        ) ?: throw PirateWeatherException(null, "No forecast data for this location")
        return spotForecast(json)
    }

    companion object {
        val gson: Gson = GsonBuilder()
            .registerTypeAdapter(TimeWeather::class.java, TimeWeatherDeserializer())
            .registerTypeAdapter(Forecast::class.java, ForecastDeserializer())
            .registerTypeAdapter(SpotForecast::class.java, SpotForecastDeserializer())
            .create()

        fun spotForecast(json: JsonObject): SpotForecast = gson.fromJson(json, SpotForecast::class.java)
    }
}
