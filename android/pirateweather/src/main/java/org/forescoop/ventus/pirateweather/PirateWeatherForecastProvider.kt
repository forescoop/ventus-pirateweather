package org.forescoop.ventus.pirateweather

import android.content.Context
import org.forescoop.ventus.data.model.SpotForecast
import org.forescoop.ventus.data.provider.ForecastLocation
import org.forescoop.ventus.data.provider.ForecastModelInfo
import org.forescoop.ventus.data.provider.ForecastProvider
import org.forescoop.ventus.data.provider.ProviderApiKeys
import org.forescoop.ventus.data.provider.ProviderLogo

class PirateWeatherForecastProvider(
    private val apiKey: () -> String? = { ProviderApiKeys.apiKey(ID) },
    private val repository: PirateWeatherRepository = PirateWeatherRepository()
) : ForecastProvider {
    override val id = ID
    override val name = "Pirate Weather"
    override val shortName = "PW"
    override val models = PirateWeatherModel.catalog.map { ForecastModelInfo(it.id, it.name, it.provider, it.summary) }
    override val defaultModelIds = PirateWeatherModel.defaultModels
    override val requiresApiKey = true
    override val isMixable = false
    override val apiKeyUrl = API_KEY_URL
    override val logo = ProviderLogo(LOGO, LOGO, ATTRIBUTION_URL, "Pirate Weather", title = "Pirate Weather")

    override suspend fun forecast(location: ForecastLocation, modelIds: List<String>): SpotForecast =
        repository.forecast(apiKey(), location.latitude, location.longitude, location.name, location.country, location.spotId, location.timeZone)

    override suspend fun searchPlaces(query: String, languageCode: String): List<ForecastLocation> =
        throw PirateWeatherException(null, "Pirate Weather place search is not used")

    val callsThisMonth: Int get() = repository.usage.callsThisMonth
    val monthlyLimit: Int get() = repository.usage.monthlyLimit
    val remainingFromServer: Int? get() = repository.usage.remainingFromServer

    companion object {
        const val ID = "pirateweather"
        const val ATTRIBUTION = "Data from Pirate Weather"
        const val ATTRIBUTION_URL = "https://pirateweather.net"
        const val API_KEY_URL = "https://pirate-weather.apiable.io/products/weatherdata/plans"
        val LOGO: Int = R.drawable.pirateweather_logo

        fun create(context: Context, apiKey: () -> String? = { ProviderApiKeys.apiKey(ID) }): PirateWeatherForecastProvider =
            PirateWeatherForecastProvider(
                apiKey,
                PirateWeatherRepository(PirateWeatherClient(usage = PirateWeatherUsage(SharedPreferencesPirateWeatherUsageStore.from(context))))
            )
    }
}
