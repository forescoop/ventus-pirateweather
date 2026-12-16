import CryptoKit
import Foundation
import Ventus

public final class PirateWeatherUsage: @unchecked Sendable {
    public static let defaultMonthlyLimit = 9_000
    public static let shared = PirateWeatherUsage()

    static let monthKey = "pirateweather.usage.month"
    static let callsKey = "pirateweather.usage.calls"
    static let remainingKey = "pirateweather.usage.remaining"
    static let remainingKeyFingerprint = "pirateweather.usage.remaining.key"
    static let remainingDayKey = "pirateweather.usage.remaining.day"

    public let monthlyLimit: Int
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    public init(defaults: UserDefaults = VentusAppGroup.defaults, monthlyLimit: Int = defaultMonthlyLimit, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.monthlyLimit = monthlyLimit
        self.now = now
    }

    public var callsThisMonth: Int {
        lock.withLock {
            defaults.string(forKey: Self.monthKey) == Self.month(now()) ? defaults.integer(forKey: Self.callsKey) : 0
        }
    }

    public var remainingFromServer: Int? {
        lock.withLock {
            defaults.object(forKey: Self.remainingKey) == nil ? nil : defaults.integer(forKey: Self.remainingKey)
        }
    }

    func reserveCall(fingerprint: String) throws {
        try lock.withLock {
            let date = now()
            let month = Self.month(date)
            if defaults.string(forKey: Self.monthKey) != month {
                defaults.set(month, forKey: Self.monthKey)
                defaults.set(0, forKey: Self.callsKey)
            }
            let calls = defaults.integer(forKey: Self.callsKey)
            guard calls < monthlyLimit else { throw PirateWeatherError.monthlyLimitReached }
            if defaults.object(forKey: Self.remainingKey) != nil,
               defaults.integer(forKey: Self.remainingKey) <= 0,
               defaults.string(forKey: Self.remainingKeyFingerprint) == fingerprint,
               defaults.string(forKey: Self.remainingDayKey) == Self.day(date) {
                throw PirateWeatherError.monthlyLimitReached
            }
            defaults.set(calls + 1, forKey: Self.callsKey)
        }
    }

    func recordRemaining(_ remaining: Int, fingerprint: String) {
        lock.withLock {
            defaults.set(remaining, forKey: Self.remainingKey)
            defaults.set(fingerprint, forKey: Self.remainingKeyFingerprint)
            defaults.set(Self.day(now()), forKey: Self.remainingDayKey)
        }
    }

    public static func fingerprint(_ apiKey: String) -> String {
        SHA256.hash(data: Data(apiKey.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func month(_ date: Date) -> String {
        let parts = Calendar.utc.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    static func day(_ date: Date) -> String {
        let parts = Calendar.utc.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

private extension Calendar {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()
}
