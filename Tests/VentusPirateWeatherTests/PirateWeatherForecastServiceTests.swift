import XCTest
@testable import Ventus
@testable import VentusPirateWeather

final class PirateWeatherForecastServiceTests: XCTestCase {
    private let bariloche = ForecastLocation(latitude: -41.13, longitude: -71.31, name: "Bariloche", region: "Río Negro", country: "Argentina", timeZone: "America/Argentina/Salta")
    private let apiKey = "secret-key-123"

    private var suites = [String]()

    override func tearDown() {
        suites.forEach { UserDefaults().removePersistentDomain(forName: $0) }
        suites.removeAll()
        super.tearDown()
    }

    private func usage(limit: Int = PirateWeatherUsage.defaultMonthlyLimit, clock: Clock = Clock(Date(timeIntervalSince1970: 1_797_163_200))) -> PirateWeatherUsage {
        let name = "PirateWeatherTests.\(UUID().uuidString)"
        suites.append(name)
        return PirateWeatherUsage(defaults: UserDefaults(suiteName: name)!, monthlyLimit: limit, now: { clock.now })
    }

    private static func response(_ url: URL?, _ status: Int, cacheControl: String? = nil, remaining: Int? = nil) -> HTTPURLResponse {
        var headers = [String: String]()
        headers["Cache-Control"] = cacheControl
        headers["Ratelimit-Remaining"] = remaining.map(String.init)
        return HTTPURLResponse(url: url ?? URL(string: "https://api.pirateweather.net")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    private func service(
        key: String? = "secret-key-123",
        cache: PirateWeatherCache = PirateWeatherCache(),
        clock: Clock = Clock(Date(timeIntervalSince1970: 1_797_163_200)),
        usage: PirateWeatherUsage? = nil,
        recorder: RequestRecorder,
        status: @escaping @Sendable () -> Int = { 200 },
        cacheControl: String? = nil,
        remaining: @escaping @Sendable () -> Int? = { nil }
    ) throws -> PirateWeatherForecastService {
        let forecast = try RecordedResponseTests.fixtureData()
        let usage = usage ?? self.usage(clock: clock)
        return PirateWeatherForecastService(apiKey: { key }, cache: cache, usage: usage, now: { clock.now }, delays: [.zero, .zero]) { request in
            await recorder.append(request)
            let code = status()
            let body = code == 200 ? forecast : Data("Kong Error".utf8)
            return (body, Self.response(request.url, code, cacheControl: cacheControl, remaining: remaining()))
        }
    }

    func testForecastSendsTheKeyOnlyInTheHeader() async throws {
        let recorder = RequestRecorder()
        let service = try service(recorder: recorder)
        let forecast = try await service.forecast(at: bariloche, modelIDs: ["pirateweather"])
        let spot = try XCTUnwrap(forecast)
        XCTAssertEqual(spot.spotname, "Bariloche")
        XCTAssertEqual(spot.country, "Argentina")
        XCTAssertEqual(spot.forecast?.windSpeed(hh: "0"), 9.7)
        let models = try await service.modelForecasts(at: bariloche, modelIDs: [])
        XCTAssertEqual(models.count, 1)
        let requests = await recorder.requests
        XCTAssertEqual(requests.map { $0.url?.absoluteString }, [
            "https://api.pirateweather.net/forecast/key/-41.1300,-71.3100?units=si&exclude=currently,minutely,daily,alerts&extend=hourly",
        ])
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), apiKey)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Encoding"), "gzip,deflate")
            XCTAssertFalse(request.url?.absoluteString.contains(apiKey) ?? true)
        }
    }

    func testTheResponseFillsNameCountryAndTimeZone() async throws {
        let service = try service(recorder: RequestRecorder())
        let bare = ForecastLocation(latitude: -41.13, longitude: -71.31, name: "")
        let forecast = try await service.forecast(at: bare, modelIDs: [])
        let spot = try XCTUnwrap(forecast)
        XCTAssertEqual(spot.spotname, "San Carlos de Bariloche")
        XCTAssertEqual(spot.country, "Argentina")
        XCTAssertEqual(spot.tz, "America/Argentina/Salta")
        XCTAssertEqual(spot.gmtHourOffset, -3)
    }

    func testMissingKeyNeverCallsTheNetwork() async throws {
        for key in [nil, "", "  "] as [String?] {
            let recorder = RequestRecorder()
            let service = try service(key: key, recorder: recorder)
            await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), PirateWeatherError.missingAPIKey)
            let count = await recorder.requests.count
            XCTAssertEqual(count, 0)
        }
    }

    func testRejectedKeyIsNotRetried() async throws {
        let recorder = RequestRecorder()
        let service = try service(recorder: recorder, status: { 401 })
        await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), PirateWeatherError.unauthorized)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 1)
    }

    func testForbiddenIsNotRetried() async throws {
        let recorder = RequestRecorder()
        let service = try service(recorder: recorder, status: { 403 })
        await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), PirateWeatherError.forbidden)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 1)
    }

    func testQuotaExhaustedStopsTheNetworkForTheDay() async throws {
        let recorder = RequestRecorder()
        let clock = Clock(Date(timeIntervalSince1970: 1_797_163_200))
        let usage = usage(clock: clock)
        let service = try service(clock: clock, usage: usage, recorder: recorder, status: { 429 })
        await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), PirateWeatherError.monthlyLimitReached)
        var count = await recorder.requests.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(usage.remainingFromServer, 0)
        await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), PirateWeatherError.monthlyLimitReached)
        count = await recorder.requests.count
        XCTAssertEqual(count, 1)
        clock.now = clock.now.addingTimeInterval(24 * 3600)
        let nextDay = try self.service(clock: clock, usage: usage, recorder: recorder)
        _ = try await nextDay.forecast(at: bariloche, modelIDs: [])
        count = await recorder.requests.count
        XCTAssertEqual(count, 2)
    }

    func testRetriesServerErrorsButNotBadRequests() async throws {
        let recorder = RequestRecorder()
        let attempts = Counter()
        let service = try service(recorder: recorder, status: { attempts.next() < 3 ? 503 : 200 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        let count = await recorder.requests.count
        XCTAssertEqual(count, 3)
        let badRecorder = RequestRecorder()
        let bad = try self.service(recorder: badRecorder, status: { 400 })
        await XCTAssertThrowsAsync(try await bad.forecast(at: self.bariloche, modelIDs: []), PirateWeatherError.http(400))
        let badCount = await badRecorder.requests.count
        XCTAssertEqual(badCount, 1)
    }

    func testGivesUpAfterTheLastRetry() async throws {
        let recorder = RequestRecorder()
        let service = try service(recorder: recorder, status: { 502 })
        await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), PirateWeatherError.http(502))
        let count = await recorder.requests.count
        XCTAssertEqual(count, 3)
    }

    func testCachesForecastsForAtLeastAnHour() async throws {
        let recorder = RequestRecorder()
        let clock = Clock(Date(timeIntervalSince1970: 1_797_163_200))
        let service = try service(clock: clock, recorder: recorder, cacheControl: "public, max-age=900")
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        clock.now = clock.now.addingTimeInterval(59 * 60)
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        var count = await recorder.requests.count
        XCTAssertEqual(count, 1)
        let nearby = ForecastLocation(latitude: -41.130_04, longitude: -71.309_98, name: "Bariloche")
        _ = try await service.forecast(at: nearby, modelIDs: [])
        count = await recorder.requests.count
        XCTAssertEqual(count, 1)
        clock.now = clock.now.addingTimeInterval(2 * 60)
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        count = await recorder.requests.count
        XCTAssertEqual(count, 2)
    }

    func testCountsEverySentRequestButNotCacheHits() async throws {
        let recorder = RequestRecorder()
        let usage = usage()
        let service = try service(usage: usage, recorder: recorder, remaining: { 8_123 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 1)
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 1)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(usage.monthlyLimit, 9_000)
        XCTAssertEqual(usage.remainingFromServer, 8_123)
        XCTAssertEqual(service.callsThisMonth, 1)
        XCTAssertEqual(service.monthlyLimit, 9_000)
        XCTAssertEqual(service.remainingFromServer, 8_123)
    }

    func testRetriesAndRejectionsAreCounted() async throws {
        let attempts = Counter()
        let usage = usage()
        let service = try service(usage: usage, recorder: RequestRecorder(), status: { attempts.next() < 3 ? 503 : 200 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 3)
        let unauthorized = try self.service(usage: usage, recorder: RequestRecorder(), status: { 401 })
        await XCTAssertThrowsAsync(try await unauthorized.forecast(at: self.bariloche, modelIDs: []), PirateWeatherError.unauthorized)
        XCTAssertEqual(usage.callsThisMonth, 4)
    }

    func testTheMonthlyLimitStopsTheNetwork() async throws {
        let recorder = RequestRecorder()
        let usage = usage(limit: 1)
        let service = try service(usage: usage, recorder: recorder)
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 1)
        let elsewhere = ForecastLocation(latitude: -34.6, longitude: -58.4, name: "Buenos Aires")
        await XCTAssertThrowsAsync(try await service.forecast(at: elsewhere, modelIDs: []), PirateWeatherError.monthlyLimitReached)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(usage.callsThisMonth, 1)
        let cached = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertNotNil(cached)
    }

    func testTheCountResetsWhenTheMonthChanges() async throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_798_761_540))
        let usage = usage(limit: 1, clock: clock)
        let service = try service(clock: clock, usage: usage, recorder: RequestRecorder())
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 1)
        clock.now = Date(timeIntervalSince1970: 1_798_761_600)
        XCTAssertEqual(usage.callsThisMonth, 0)
        let elsewhere = ForecastLocation(latitude: -34.6, longitude: -58.4, name: "Buenos Aires")
        _ = try await service.forecast(at: elsewhere, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 1)
        XCTAssertEqual(PirateWeatherUsage.month(Date(timeIntervalSince1970: 1_798_761_540)), "2026-12")
        XCTAssertEqual(PirateWeatherUsage.month(Date(timeIntervalSince1970: 1_798_761_600)), "2027-01")
    }

    func testServerRemainingZeroOnlyStopsThatKey() async throws {
        let recorder = RequestRecorder()
        let clock = Clock(Date(timeIntervalSince1970: 1_797_163_200))
        let usage = usage(clock: clock)
        let service = try service(clock: clock, usage: usage, recorder: recorder, remaining: { 0 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.remainingFromServer, 0)
        let elsewhere = ForecastLocation(latitude: -34.6, longitude: -58.4, name: "Buenos Aires")
        await XCTAssertThrowsAsync(try await service.forecast(at: elsewhere, modelIDs: []), PirateWeatherError.monthlyLimitReached)
        var count = await recorder.requests.count
        XCTAssertEqual(count, 1)
        let otherKey = try self.service(key: "another-key", clock: clock, usage: usage, recorder: recorder, remaining: { 41 })
        _ = try await otherKey.forecast(at: elsewhere, modelIDs: [])
        XCTAssertEqual(usage.remainingFromServer, 41)
        count = await recorder.requests.count
        XCTAssertEqual(count, 2)
    }

    func testFingerprintNeverContainsTheKey() async throws {
        for key in [apiKey, "abc", "0123456789abcdef", "0123456789abcdef0123456789abcdef"] {
            let fingerprint = PirateWeatherUsage.fingerprint(key)
            XCTAssertEqual(fingerprint.count, 16)
            XCTAssertNotEqual(fingerprint, key)
            XCTAssertFalse(fingerprint.contains(key), key)
            XCTAssertTrue(fingerprint.allSatisfy(\.isHexDigit))
        }
        XCTAssertEqual(PirateWeatherUsage.fingerprint("abc"), "ba7816bf8f01cfea")
        let usage = usage()
        let service = try service(usage: usage, recorder: RequestRecorder(), remaining: { 9 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        let stored = UserDefaults(suiteName: suites.last!)!.dictionaryRepresentation()
        XCTAssertFalse(stored.keys.filter { $0.hasPrefix("pirateweather.") }.isEmpty)
        for (key, value) in stored where key.hasPrefix("pirateweather.") {
            XCTAssertFalse(key.contains(apiKey))
            XCTAssertFalse("\(value)".contains(apiKey))
        }
    }

    func testForecastLifetimeIsClamped() {
        let now = Date(timeIntervalSince1970: 1_797_163_200)
        XCTAssertEqual(PirateWeatherCache.forecastExpiry(nil, now: now), now.addingTimeInterval(60 * 60))
        XCTAssertEqual(PirateWeatherCache.forecastExpiry(60, now: now), now.addingTimeInterval(60 * 60))
        XCTAssertEqual(PirateWeatherCache.forecastExpiry(2 * 3600, now: now), now.addingTimeInterval(2 * 3600))
        XCTAssertEqual(PirateWeatherCache.forecastExpiry(30 * 24 * 3600, now: now), now.addingTimeInterval(6 * 3600))
    }

    func testExpiredForecastsAreDropped() async {
        let cache = PirateWeatherCache()
        let url = URL(string: "https://api.pirateweather.net/forecast/key/0.0000,0.0000")!
        let now = Date(timeIntervalSince1970: 1_797_163_200)
        await cache.storeForecast(Data("a".utf8), for: url, maxAge: nil, now: now)
        let fresh = await cache.forecast(for: url, now: now.addingTimeInterval(60))
        XCTAssertEqual(fresh, Data("a".utf8))
        let stale = await cache.forecast(for: url, now: now.addingTimeInterval(3600 + 1))
        XCTAssertNil(stale)
    }

    func testParsesMaxAge() {
        XCTAssertEqual(PirateWeatherCache.maxAge("public, max-age=900"), 900)
        XCTAssertEqual(PirateWeatherCache.maxAge("Max-Age=\"60\""), 60)
        XCTAssertNil(PirateWeatherCache.maxAge("no-cache"))
        XCTAssertNil(PirateWeatherCache.maxAge("max-age=soon"))
        XCTAssertNil(PirateWeatherCache.maxAge(nil))
    }

    func testBrokenResponses() async throws {
        let notJSON = PirateWeatherForecastService(apiKey: { "k" }, cache: PirateWeatherCache(), usage: usage(), delays: []) { request in
            (Data("not json".utf8), Self.response(request.url, 200))
        }
        await XCTAssertThrowsAsync(try await notJSON.forecast(at: self.bariloche, modelIDs: []), PirateWeatherError.invalidResponse)
        let array = PirateWeatherForecastService(apiKey: { "k" }, cache: PirateWeatherCache(), usage: usage(), delays: []) { request in
            (Data("[]".utf8), Self.response(request.url, 200))
        }
        await XCTAssertThrowsAsync(try await array.forecast(at: self.bariloche, modelIDs: []), PirateWeatherError.invalidResponse)
        let empty = PirateWeatherForecastService(apiKey: { "k" }, cache: PirateWeatherCache(), usage: usage(), delays: []) { request in
            (Data(#"{"hourly":{"data":[]}}"#.utf8), Self.response(request.url, 200))
        }
        let nothing = try await empty.forecast(at: bariloche, modelIDs: [])
        XCTAssertNil(nothing)
        let invalid = ForecastLocation(latitude: 120, longitude: 0, name: "Nowhere")
        await XCTAssertThrowsAsync(try await empty.forecast(at: invalid, modelIDs: []), PirateWeatherError.invalidRequest)
    }

    func testFailureDescriptionsLeaveOutTheLocation() {
        XCTAssertEqual(PirateWeatherForecastService.describe(PirateWeatherError.http(503)), "http(503)")
        let timeout = URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://api.pirateweather.net/forecast/key/59.9118,10.7664"])
        let described = PirateWeatherForecastService.describe(timeout)
        XCTAssertTrue(described.contains("\(NSURLErrorTimedOut)"), described)
        XCTAssertFalse(described.contains("59.9118"), described)
    }

    func testSearchIsLeftToOtherProviders() async {
        await XCTAssertThrowsAsync(try await PirateWeatherForecastService(apiKey: { "k" }, usage: usage()).searchPlaces("Bariloche"), PirateWeatherError.searchUnavailable)
    }

    func testDescribesItsModel() {
        let provider = PirateWeatherForecastService(apiKey: { nil }, usage: usage())
        XCTAssertEqual(provider.providerName, "Pirate Weather")
        XCTAssertEqual(provider.providerShortName, "PW")
        XCTAssertEqual(provider.availableModels.map(\.id), ["pirateweather"])
        XCTAssertEqual(provider.availableModels.first?.provider, "Pirate Weather")
        XCTAssertEqual(provider.defaultModelIDs, ["pirateweather"])
        XCTAssertEqual(provider.modelGroups.map(\.name), ["Pirate Weather"])
        XCTAssertNil(provider.model(id: "9101"))
        XCTAssertEqual(PirateWeatherForecastService.providerID, "pirateweather")
        XCTAssertEqual(PirateWeatherForecastService.attribution, "Data from Pirate Weather")
        XCTAssertEqual(PirateWeatherForecastService.attributionURL.absoluteString, "https://pirateweather.net")
        XCTAssertEqual(PirateWeatherForecastService.apiKeyURL.absoluteString, "https://pirate-weather.apiable.io/products/weatherdata/plans")
    }

    func testItIsUsedOnlyWhenTurnedOnWithAKey() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "pirateweather-registry-\(UUID().uuidString)"))
        let previousStore = ForecastProviderKeys.store
        ForecastProviderKeys.store = InMemoryForecastProviderKeyStore()
        ForecastProviderRegistry.removeAllProviders()
        ForecastProviderRegistry.register(PirateWeatherForecastService.option)
        defer {
            ForecastProviderRegistry.removeAllProviders()
            ForecastProviderKeys.store = previousStore
        }
        let option = try XCTUnwrap(ForecastProviderRegistry.options.first)
        XCTAssertEqual(option.id, "pirateweather")
        XCTAssertEqual(option.name, "Pirate Weather")
        XCTAssertTrue(option.requiresAPIKey)
        XCTAssertFalse(option.isMixable)
        XCTAssertEqual(option.apiKeyURL, PirateWeatherForecastService.apiKeyURL)
        XCTAssertEqual(option.logo?.title, "Pirate Weather")
        XCTAssertEqual(option.logo?.link, PirateWeatherForecastService.attributionURL)
        XCTAssertFalse(ForecastProviderRegistry.current(in: defaults) is PirateWeatherForecastService)
        ForecastProviderRegistry.setEnabled("pirateweather", true, in: defaults)
        XCTAssertFalse(ForecastProviderRegistry.current(in: defaults) is PirateWeatherForecastService)
        ForecastProviderKeys.setAPIKey("test-key", for: "pirateweather")
        XCTAssertTrue(ForecastProviderRegistry.current(in: defaults) is PirateWeatherForecastService)
    }

    func testEveryModelHasASummaryInEveryLanguage() {
        for language in ["en", "es", "de", "fr", "pt"] {
            for model in PirateWeatherModel.catalog {
                XCTAssertNotNil(PirateWeatherModel.summaries[language]?[model.id], "\(language) \(model.id)")
            }
        }
        XCTAssertEqual(PirateWeatherModel.summary(id: "pirateweather", language: "ja"), PirateWeatherModel.summary(id: "pirateweather", language: "en"))
    }
}

final class Clock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

actor RequestRecorder {
    private(set) var requests = [URLRequest]()
    func append(_ request: URLRequest) {
        requests.append(request)
    }
}

func XCTAssertThrowsAsync<E: Error & Equatable>(_ expression: @autoclosure () async throws -> some Any, _ expected: E, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("Expected \(expected)", file: file, line: line)
    } catch let error as E {
        XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
        XCTFail("Unexpected \(error)", file: file, line: line)
    }
}
