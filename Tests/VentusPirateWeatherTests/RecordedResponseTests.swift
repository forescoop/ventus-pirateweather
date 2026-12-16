import XCTest
@testable import Ventus
@testable import VentusPirateWeather

final class RecordedResponseTests: XCTestCase {
    static let forecastFixture = "pirateweather-forecast-bariloche.json"

    static func fixtureData(_ name: String = forecastFixture) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Fixtures/\(name)"))
    }

    private func response() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Self.fixtureData()) as? [String: Any])
    }

    private func translate(timeZone: String? = "America/Argentina/Salta") throws -> [String: Any] {
        try XCTUnwrap(PirateWeatherForecastTranslator.spotForecastMap(
            response: try response(), coordinate: (-41.13, -71.31), timeZone: timeZone))
    }

    private func series(_ map: [String: Any], _ key: String) -> [String: Any] {
        (((map["forecast"] as? [String: Any])?["pirateweather"] as? [String: Any])?[key] as? [String: Any]) ?? [:]
    }

    private func value(_ map: [String: Any], _ key: String, _ hour: Int) -> Double? {
        (series(map, key)[String(hour)] as? NSNumber)?.doubleValue
    }

    func testTimestampsBecomeHourOffsetsFromTheFirstHour() throws {
        let map = try translate()
        let info = try XCTUnwrap((map["forecast"] as? [String: Any])?["pirateweather"] as? [String: Any])
        XCTAssertEqual(info["initstamp"] as? Int, 1_797_163_200)
        XCTAssertEqual(info["model_name"] as? String, "Pirate Weather")
        XCTAssertEqual(Set(series(map, "WINDSPD").keys), Set((0..<24).filter { $0 != 7 }.map(String.init)))
        XCTAssertEqual(series(map, "TMP").count, 24)
        XCTAssertEqual(map["models"] as? [Int], [])
    }

    func testWindIsConvertedFromMetersPerSecondToKnots() throws {
        let map = try translate()
        XCTAssertEqual(value(map, "WINDSPD", 0), 9.7)
        XCTAssertEqual(value(map, "WINDSPD", 2), 19.4)
        XCTAssertEqual(value(map, "WINDSPD", 5), 0)
        XCTAssertEqual(value(map, "WINDSPD", 23), 22.5)
        XCTAssertEqual(value(map, "GUST", 0), 18.3)
        XCTAssertEqual(value(map, "GUST", 2), 33.6)
    }

    func testOtherUnitsPassThroughOrBecomePercentages() throws {
        let map = try translate()
        XCTAssertEqual(value(map, "TMP", 0), 14.2)
        XCTAssertEqual(value(map, "TMPE", 23), 10.0)
        XCTAssertEqual(value(map, "WINDDIR", 2), 359)
        XCTAssertEqual(value(map, "WINDDIR", 3), 4)
        XCTAssertEqual(series(map, "WINDIRNAME")["2"] as? String, "N")
        XCTAssertEqual(series(map, "WINDIRNAME")["0"] as? String, "W")
        XCTAssertEqual(value(map, "TCDC", 0), 5)
        XCTAssertEqual(value(map, "TCDC", 1), 10)
        XCTAssertEqual(value(map, "TCDC", 10), 100)
        XCTAssertEqual(value(map, "RH", 0), 44)
        XCTAssertEqual(value(map, "SLP", 0), 1012.3)
    }

    func testMissingValuesStayMissing() throws {
        let map = try translate()
        XCTAssertNil(series(map, "WINDSPD")["7"])
        XCTAssertNil(series(map, "GUST")["7"])
        XCTAssertNotNil(series(map, "WINDDIR")["7"])
        XCTAssertNil(series(map, "GUST")["1"])
        XCTAssertNil(series(map, "TCDC")["2"])
        XCTAssertNil(series(map, "RH")["2"])
        XCTAssertNil(series(map, "SLP")["3"])
        XCTAssertNil(series(map, "APCP1")["5"])
        XCTAssertNil(series(map, "APCP1")["0"])
        XCTAssertTrue(series(map, "LCDC").isEmpty)
        XCTAssertTrue(series(map, "FLHGT").isEmpty)
    }

    func testPrecipitationCoversTheFollowingHour() throws {
        let map = try translate()
        XCTAssertEqual(value(map, "APCP1", 1), 0)
        XCTAssertEqual(value(map, "APCP1", 11), 0.4)
        XCTAssertEqual(value(map, "APCP1", 13), 2.5)
        XCTAssertEqual(value(map, "APCP1", 15), 3.0)
        XCTAssertEqual(value(map, "APCP1", 24), 0)
        XCTAssertEqual(series(map, "APCP1").count, 23)
    }

    func testLocationTimeZoneAndSun() throws {
        let map = try translate()
        XCTAssertEqual(map["tz"] as? String, "America/Argentina/Salta")
        XCTAssertEqual(map["gmt_hour_offset"] as? Int, -3)
        XCTAssertEqual(map["lat"] as? Double, -41.13)
        XCTAssertEqual(map["lon"] as? Double, -71.31)
        XCTAssertEqual(map["alt"] as? Int, 790)
        XCTAssertEqual(map["spotname"] as? String, "San Carlos de Bariloche")
        XCTAssertEqual(map["country"] as? String, "Argentina")
        XCTAssertEqual(map["sunrise"] as? String, "06:06")
        XCTAssertEqual(map["sunset"] as? String, "21:13")
    }

    func testTheResponseTimeZoneIsUsedWhenTheLocationHasNone() throws {
        let map = try translate(timeZone: nil)
        XCTAssertEqual(map["tz"] as? String, "America/Argentina/Salta")
        XCTAssertEqual(map["gmt_hour_offset"] as? Int, -3)
    }

    func testUnknownTimeZoneFallsBackToTheOffsetThenLongitude() throws {
        var object = try response()
        object["timezone"] = "Nowhere/Unknown"
        let withOffset = try XCTUnwrap(PirateWeatherForecastTranslator.spotForecastMap(response: object))
        XCTAssertNil(withOffset["tz"])
        XCTAssertEqual(withOffset["gmt_hour_offset"] as? Int, -3)
        object["offset"] = nil
        let withoutOffset = try XCTUnwrap(PirateWeatherForecastTranslator.spotForecastMap(response: object))
        XCTAssertEqual(withoutOffset["gmt_hour_offset"] as? Int, -5)
        XCTAssertEqual(withoutOffset["lat"] as? Double, -41.13)
    }

    func testTranslatesIntoASpotForecast() throws {
        let spot = try XCTUnwrap(try SpotForecast(map: try translate()))
        XCTAssertEqual(spot.forecast?.windSpeed(hh: "0"), 9.7)
        XCTAssertEqual(spot.forecast?.precipitation1(hh: "13"), 2.5)
    }

    func testEmptyOrBrokenResponses() {
        XCTAssertNil(PirateWeatherForecastTranslator.spotForecastMap(response: [:]))
        XCTAssertNil(PirateWeatherForecastTranslator.spotForecastMap(response: ["hourly": ["data": []]]))
        XCTAssertNil(PirateWeatherForecastTranslator.spotForecastMap(response: ["hourly": ["data": [["time": "soon", "windSpeed": 3.0]]]]))
        XCTAssertNil(PirateWeatherForecastTranslator.spotForecastMap(response: ["hourly": ["data": [["time": 1_797_163_200, "temperature": 3.0]]]]))
        XCTAssertNil(PirateWeatherForecastTranslator.spotForecastMap(response: ["hourly": ["data": [["time": 1_797_163_200, "windSpeed": -999]]]]))
    }

    func testURLs() throws {
        let url = try XCTUnwrap(PirateWeatherForecastTranslator.forecastURL(latitude: -41.130_04, longitude: -71.31))
        XCTAssertEqual(url.absoluteString, "https://api.pirateweather.net/forecast/key/-41.1300,-71.3100?units=si&exclude=currently,minutely,daily,alerts&extend=hourly")
        XCTAssertNil(PirateWeatherForecastTranslator.forecastURL(latitude: 91, longitude: 0))
        XCTAssertNil(PirateWeatherForecastTranslator.forecastURL(latitude: .nan, longitude: 0))
    }
}
