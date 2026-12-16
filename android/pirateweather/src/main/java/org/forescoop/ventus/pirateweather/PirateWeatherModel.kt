package org.forescoop.ventus.pirateweather

import java.util.Locale

data class PirateWeatherModel(val id: String, val name: String, val provider: String) {
    val summary: String? get() = summary(id)

    companion object {
        val catalog = listOf(
            PirateWeatherModel("pirateweather", "Pirate Weather", "Pirate Weather"),
        )

        val defaultModels = catalog.map { it.id }

        val summaries: Map<String, Map<String, String>> = mapOf(
            "en" to mapOf(
                "pirateweather" to "Pirate Weather's hourly forecast, built from open NOAA, ECMWF and other public models. Up to 7 days.",
            ),
            "es" to mapOf(
                "pirateweather" to "Pronóstico horario de Pirate Weather, elaborado con modelos abiertos de NOAA, ECMWF y otros modelos públicos. Hasta 7 días.",
            ),
            "de" to mapOf(
                "pirateweather" to "Stündliche Vorhersage von Pirate Weather, erstellt aus offenen Modellen von NOAA, ECMWF und weiteren öffentlichen Quellen. Bis zu 7 Tage.",
            ),
            "fr" to mapOf(
                "pirateweather" to "Prévisions horaires de Pirate Weather, construites à partir des modèles ouverts de la NOAA, de l'ECMWF et d'autres modèles publics. Jusqu'à 7 jours.",
            ),
            "pt" to mapOf(
                "pirateweather" to "Previsão horária da Pirate Weather, feita a partir de modelos abertos da NOAA, do ECMWF e de outros modelos públicos. Até 7 dias.",
            ),
        )

        fun summary(id: String, language: String = Locale.getDefault().language): String? =
            summaries[language]?.get(id) ?: summaries["en"]?.get(id)

        fun model(id: String): PirateWeatherModel? = catalog.firstOrNull { it.id == id }
    }
}
