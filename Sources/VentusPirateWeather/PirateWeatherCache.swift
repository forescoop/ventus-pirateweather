import Foundation

public actor PirateWeatherCache {
    public struct Entry: Sendable, Equatable {
        public let data: Data
        public let expires: Date
    }

    public static let shared = PirateWeatherCache()
    public static let minimumForecastLifetime: TimeInterval = 60 * 60
    public static let maximumForecastLifetime: TimeInterval = 6 * 3600

    private var forecasts = [URL: Entry]()

    public init() {}

    public func forecast(for url: URL, now: Date) -> Data? {
        guard let entry = forecasts[url] else { return nil }
        guard entry.expires > now else {
            forecasts[url] = nil
            return nil
        }
        return entry.data
    }

    public func storeForecast(_ data: Data, for url: URL, maxAge: TimeInterval?, now: Date) {
        forecasts = forecasts.filter { $0.value.expires > now }
        forecasts[url] = Entry(data: data, expires: Self.forecastExpiry(maxAge, now: now))
    }

    public func removeAll() {
        forecasts.removeAll()
    }

    static func forecastExpiry(_ maxAge: TimeInterval?, now: Date) -> Date {
        now.addingTimeInterval(min(max(maxAge ?? 0, minimumForecastLifetime), maximumForecastLifetime))
    }

    static func maxAge(_ cacheControl: String?) -> TimeInterval? {
        guard let cacheControl else { return nil }
        for directive in cacheControl.split(separator: ",") {
            let parts = directive.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0].lowercased() == "max-age", let seconds = TimeInterval(parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))), seconds >= 0 {
                return seconds
            }
        }
        return nil
    }
}
