import Foundation
import OSLog
import Ventus

public enum PirateWeatherError: Error, Equatable {
    case missingAPIKey
    case invalidRequest
    case unauthorized
    case forbidden
    case http(Int)
    case invalidResponse
    case searchUnavailable
    case monthlyLimitReached
}

public struct PirateWeatherForecastService: ForecastProviding {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let logger = Logger(subsystem: "org.forescoop.ventus", category: "PirateWeather")

    private let apiKey: @Sendable () -> String?
    private let cache: PirateWeatherCache
    private let usage: PirateWeatherUsage
    private let now: @Sendable () -> Date
    private let delays: [Duration]
    private let transport: Transport

    public init(
        apiKey: @escaping @Sendable () -> String?,
        cache: PirateWeatherCache = .shared,
        usage: PirateWeatherUsage = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        delays: [Duration] = [.seconds(1), .seconds(3)],
        transport: @escaping Transport = urlSessionTransport
    ) {
        self.apiKey = apiKey
        self.cache = cache
        self.usage = usage
        self.now = now
        self.delays = delays
        self.transport = transport
    }

    public static let providerID = "pirateweather"
    public static let attribution = "Data from Pirate Weather"
    public static let attributionURL = URL(string: "https://pirateweather.net")!
    public static let apiKeyURL = URL(string: "https://pirate-weather.apiable.io/products/weatherdata/plans")!
    public static let logoImageName = "PirateWeatherLogo"
    public static let logo = ForecastProviderLogo(imageName: logoImageName, bundle: .module, link: attributionURL, accessibilityLabel: "Pirate Weather", title: "Pirate Weather")

    public static let option = option(apiKey: { ForecastProviderKeys.apiKey(for: providerID) })

    public static func option(apiKey: @escaping @Sendable () -> String?) -> ForecastProviderOption {
        ForecastProviderOption(
            id: providerID,
            name: "Pirate Weather",
            requiresAPIKey: true,
            isMixable: false,
            apiKeyURL: apiKeyURL,
            logo: logo
        ) { PirateWeatherForecastService(apiKey: apiKey) }
    }

    public var providerName: String { "Pirate Weather" }
    public var providerShortName: String { "PW" }
    public var availableModels: [ForecastModelInfo] {
        PirateWeatherModel.catalog.map { ForecastModelInfo(id: $0.id, name: $0.name, provider: $0.provider, summary: $0.summary) }
    }
    public var defaultModelIDs: [String] { PirateWeatherModel.defaultModels }
    public var callsThisMonth: Int { usage.callsThisMonth }
    public var monthlyLimit: Int { usage.monthlyLimit }
    public var remainingFromServer: Int? { usage.remainingFromServer }

    public func forecast(at location: ForecastLocation, modelIDs: [String]) async throws -> SpotForecast? {
        guard let map = try await forecastMap(at: location) else { return nil }
        return try SpotForecast(map: map)
    }

    public func modelForecasts(at location: ForecastLocation, modelIDs: [String]) async throws -> [SpotForecast] {
        guard let map = try await forecastMap(at: location) else { return [] }
        return [try SpotForecast(map: map)].compactMap { $0 }
    }

    public func searchPlaces(_ query: String) async throws -> [ForecastLocation] {
        throw PirateWeatherError.searchUnavailable
    }

    private func forecastMap(at location: ForecastLocation) async throws -> [String: Any]? {
        guard let key = apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            Self.logger.error("No API key")
            throw PirateWeatherError.missingAPIKey
        }
        guard let url = PirateWeatherForecastTranslator.forecastURL(latitude: location.latitude, longitude: location.longitude) else {
            Self.logger.error("No forecast request URL for \(location.latitude, privacy: .private), \(location.longitude, privacy: .private)")
            throw PirateWeatherError.invalidRequest
        }
        let data = try await forecast(url, key: key)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Self.logger.error("Forecast response is not a JSON object (\(data.count, privacy: .public) bytes): \(Self.preview(data), privacy: .private)")
            throw PirateWeatherError.invalidResponse
        }
        let map = PirateWeatherForecastTranslator.spotForecastMap(
            response: object,
            spotID: location.spotID ?? "0",
            name: location.name.isEmpty ? nil : location.name,
            country: location.country,
            coordinate: (location.latitude, location.longitude),
            timeZone: location.timeZone
        )
        if map == nil {
            Self.logger.error("No usable forecast hours (\(data.count, privacy: .public) bytes): \(Self.preview(data), privacy: .private)")
        }
        return map
    }

    func forecast(_ url: URL, key: String) async throws -> Data {
        if let data = await cache.forecast(for: url, now: now()) { return data }
        let (data, response) = try await fetch(url, key: key)
        let maxAge = PirateWeatherCache.maxAge(response.value(forHTTPHeaderField: "Cache-Control"))
        await cache.storeForecast(data, for: url, maxAge: maxAge, now: now())
        return data
    }

    func fetch(_ url: URL, key: String) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("gzip,deflate", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let fingerprint = PirateWeatherUsage.fingerprint(key)
        do {
            return try await Self.retrying(delays: delays) {
                do {
                    try usage.reserveCall(fingerprint: fingerprint)
                } catch {
                    Self.logger.error("Monthly Pirate Weather call budget reached (\(usage.callsThisMonth, privacy: .public) of \(usage.monthlyLimit, privacy: .public))")
                    throw error
                }
                let (data, response) = try await transport(request)
                if let remaining = response.value(forHTTPHeaderField: "Ratelimit-Remaining").flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) {
                    usage.recordRemaining(remaining, fingerprint: fingerprint)
                }
                guard (200..<300).contains(response.statusCode) else {
                    Self.logger.error("HTTP \(response.statusCode, privacy: .public): \(Self.preview(data), privacy: .private) for \(url.absoluteString, privacy: .private)")
                    if response.statusCode == 429 { usage.recordRemaining(0, fingerprint: fingerprint) }
                    throw Self.error(status: response.statusCode)
                }
                return (data, response)
            }
        } catch let error as PirateWeatherError {
            throw error
        } catch {
            Self.logger.error("Request failed: \(Self.describe(error), privacy: .public) for \(url.absoluteString, privacy: .private)")
            throw error
        }
    }

    static func error(status: Int) -> PirateWeatherError {
        switch status {
        case 401: .unauthorized
        case 403: .forbidden
        case 429: .monthlyLimitReached
        default: .http(status)
        }
    }

    static func preview(_ data: Data, limit: Int = 300) -> String {
        String(decoding: data.prefix(limit), as: UTF8.self)
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? PirateWeatherError { return "\(error)" }
        let nsError = error as NSError
        return "\(type(of: error)) \(nsError.domain) \(nsError.code)"
    }

    public static let urlSessionTransport: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PirateWeatherError.invalidResponse }
        return (data, http)
    }

    static func isRetryable(_ error: Error) -> Bool {
        if case PirateWeatherError.http(let code) = error { return (500..<600).contains(code) }
        return (error as? URLError)?.code == .timedOut
    }

    static func retrying<T>(delays: [Duration] = [.seconds(1), .seconds(3)], _ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch {
                guard isRetryable(error), attempt < delays.count else { throw error }
                try await Task.sleep(for: delays[attempt])
                attempt += 1
            }
        }
    }
}
