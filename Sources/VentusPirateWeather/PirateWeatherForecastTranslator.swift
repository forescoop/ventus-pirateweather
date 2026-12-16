import Foundation
import Ventus

public enum PirateWeatherForecastTranslator {
    public static let baseURL = "https://api.pirateweather.net"
    public static let keyPlaceholder = "key"
    public static let metersPerSecondToKnots = 3600.0 / 1852.0
    public static let missingValue = -999.0

    public static func forecastURL(latitude: Double, longitude: Double) -> URL? {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        var components = URLComponents(string: "\(baseURL)/forecast/\(keyPlaceholder)/\(coordinateKey(latitude: latitude, longitude: longitude))")
        components?.queryItems = [
            URLQueryItem(name: "units", value: "si"),
            URLQueryItem(name: "exclude", value: "currently,minutely,daily,alerts"),
            URLQueryItem(name: "extend", value: "hourly"),
        ]
        return components?.url
    }

    public static func coordinateKey(latitude: Double, longitude: Double) -> String {
        String(format: "%.4f,%.4f", latitude, longitude)
    }

    public static func spotForecastMap(
        response: [String: Any],
        spotID: String = "0",
        name: String? = nil,
        country: String? = nil,
        coordinate: (latitude: Double, longitude: Double)? = nil,
        timeZone identifier: String? = nil
    ) -> [String: Any]? {
        let hourly = ((response["hourly"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
        let steps = hourly.compactMap { item -> (Int, [String: Any])? in
            guard let time = measured(item["time"]) else { return nil }
            return (Int(time), item)
        }
        guard let start = steps.first?.0, let model = PirateWeatherModel.catalog.first else { return nil }
        var fields = [String: [String: Any]]()
        func set(_ type: TypeOfWeather, _ hour: Int, _ value: Any) {
            fields[type.rawValue, default: [:]][String(hour)] = value
        }
        for (time, item) in steps {
            let hour = (time - start) / 3600
            guard hour >= 0 else { continue }
            if let speed = measured(item["windSpeed"]), speed >= 0 { set(.WINDSPD, hour, NSNumber(value: knots(speed))) }
            if let gust = measured(item["windGust"]), gust >= 0 { set(.GUST, hour, NSNumber(value: knots(gust))) }
            if let degrees = measured(item["windBearing"]) {
                set(.WINDDIR, hour, NSNumber(value: degrees))
                set(.WINDIRNAME, hour, directionName(degrees))
            }
            if let temperature = measured(item["temperature"]) {
                set(.TMP, hour, NSNumber(value: temperature))
                set(.TMPE, hour, NSNumber(value: temperature))
            }
            if let cloud = measured(item["cloudCover"]), cloud >= 0 { set(.TCDC, hour, NSNumber(value: Int((cloud * 100).rounded()))) }
            if let humidity = measured(item["humidity"]), humidity >= 0 { set(.RH, hour, NSNumber(value: Int((humidity * 100).rounded()))) }
            if let pressure = measured(item["pressure"]), pressure > 0 { set(.SLP, hour, NSNumber(value: pressure)) }
            if let intensity = measured(item["precipIntensity"]), intensity >= 0 { set(.APCP1, hour + 1, NSNumber(value: intensity)) }
        }
        guard let wind = fields[TypeOfWeather.WINDSPD.rawValue], !wind.isEmpty else { return nil }
        var info: [String: Any] = ["initstamp": start, "model_name": model.name]
        for (key, value) in fields { info[key] = value }
        let flags = response["flags"] as? [String: Any]
        let latitude = coordinate?.latitude ?? measured(response["latitude"]) ?? 0
        let longitude = coordinate?.longitude ?? measured(response["longitude"]) ?? 0
        let zoneName = identifier ?? (response["timezone"] as? String)
        let zone = zoneName.flatMap(TimeZone.init(identifier:))
        let startDate = Date(timeIntervalSince1970: TimeInterval(start))
        let offsetSeconds = zone?.secondsFromGMT(for: startDate)
            ?? measured(response["offset"]).map { Int(($0 * 3600).rounded()) }
            ?? Int((longitude / 15).rounded()) * 3600
        var map: [String: Any] = [
            "id_spot": spotID,
            "spotname": name ?? (flags?["nearestCity"] as? String) ?? "",
            "country": country ?? (flags?["nearestCountry"] as? String) ?? "",
            "lat": latitude,
            "lon": longitude,
            "alt": Int((measured(response["elevation"]) ?? 0).rounded()),
            "gmt_hour_offset": offsetSeconds / 3600,
            "models": [Int(model.id)].compactMap { $0 },
            "forecast": [model.id: info],
        ]
        if zone != nil, let zoneName { map["tz"] = zoneName }
        if let sunrise = sunTime(rising: true, on: startDate, latitude: latitude, longitude: longitude, offsetSeconds: offsetSeconds) { map["sunrise"] = sunrise }
        if let sunset = sunTime(rising: false, on: startDate, latitude: latitude, longitude: longitude, offsetSeconds: offsetSeconds) { map["sunset"] = sunset }
        return map
    }

    static func measured(_ value: Any?) -> Double? {
        guard let value, let number = number(value), number != missingValue else { return nil }
        return number
    }

    static func knots(_ metersPerSecond: Double) -> Double {
        (metersPerSecond * metersPerSecondToKnots * 10).rounded() / 10
    }

    static func sunTime(rising: Bool, on date: Date, latitude: Double, longitude: Double, offsetSeconds: Int) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offsetSeconds) ?? .gmt
        guard let day = calendar.ordinality(of: .day, in: .year, for: date) else { return nil }
        let radians = Double.pi / 180
        let longitudeHour = longitude / 15
        let t = Double(day) + ((rising ? 6 : 18) - longitudeHour) / 24
        let anomaly = 0.9856 * t - 3.289
        var trueLongitude = anomaly + 1.916 * sin(anomaly * radians) + 0.020 * sin(2 * anomaly * radians) + 282.634
        trueLongitude = (trueLongitude.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        var ascension = atan(0.91764 * tan(trueLongitude * radians)) / radians
        ascension = (ascension.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        ascension += (floor(trueLongitude / 90) - floor(ascension / 90)) * 90
        ascension /= 15
        let sinDeclination = 0.39782 * sin(trueLongitude * radians)
        let cosDeclination = cos(asin(sinDeclination))
        let cosHour = (cos(90.833 * radians) - sinDeclination * sin(latitude * radians)) / (cosDeclination * cos(latitude * radians))
        guard (-1...1).contains(cosHour) else { return nil }
        let hourAngle = (rising ? 360 - acos(cosHour) / radians : acos(cosHour) / radians) / 15
        let local = hourAngle + ascension - 0.06571 * t - 6.622
        let universal = local - longitudeHour
        let minutes = Int((universal * 60 + Double(offsetSeconds) / 60).rounded())
        let wrapped = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", wrapped / 60, wrapped % 60)
    }

    static func directionName(_ degrees: Double) -> String {
        let compass = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        let normalized = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return compass[Int((normalized / 22.5).rounded()) % compass.count]
    }

    static func number(_ value: Any) -> Double? {
        switch value {
        case let value as Double: value.isFinite ? value : nil
        case let value as Int: Double(value)
        case let value as NSNumber: value.doubleValue.isFinite ? value.doubleValue : nil
        default: nil
        }
    }
}
