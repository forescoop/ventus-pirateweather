import Foundation
import Ventus

public struct PirateWeatherModel: Sendable, Equatable {
    public let id: String
    public let name: String
    public let provider: String

    public var summary: String? { Self.summary(id: id) }

    public static var currentLanguage: String {
        String((AppLanguageStore.currentLocale.language.languageCode?.identifier ?? "en").prefix(2))
    }

    public static func summary(id: String, language: String = currentLanguage) -> String? {
        summaries[language]?[id] ?? summaries["en"]?[id]
    }

    public static let summaries: [String: [String: String]] = [
        "en": [
            "pirateweather": "Pirate Weather's hourly forecast, built from open NOAA, ECMWF and other public models. Up to 7 days.",
        ],
        "es": [
            "pirateweather": "Pronóstico horario de Pirate Weather, elaborado con modelos abiertos de NOAA, ECMWF y otros modelos públicos. Hasta 7 días.",
        ],
        "de": [
            "pirateweather": "Stündliche Vorhersage von Pirate Weather, erstellt aus offenen Modellen von NOAA, ECMWF und weiteren öffentlichen Quellen. Bis zu 7 Tage.",
        ],
        "fr": [
            "pirateweather": "Prévisions horaires de Pirate Weather, construites à partir des modèles ouverts de la NOAA, de l'ECMWF et d'autres modèles publics. Jusqu'à 7 jours.",
        ],
        "pt": [
            "pirateweather": "Previsão horária da Pirate Weather, feita a partir de modelos abertos da NOAA, do ECMWF e de outros modelos públicos. Até 7 dias.",
        ],
    ]

    public static let catalog: [PirateWeatherModel] = [
        PirateWeatherModel(id: "pirateweather", name: "Pirate Weather", provider: "Pirate Weather"),
    ]

    public static let defaultModels = catalog.map(\.id)

    public static func model(id: String) -> PirateWeatherModel? {
        catalog.first { $0.id == id }
    }
}
