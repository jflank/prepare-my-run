import Foundation
import CoreLocation

/// Current weather and recent rain or snow near the start, from Open-Meteo's
/// free forecast API (https://open-meteo.com/en/docs), which needs no key.
///
/// Only used when "Weather and trail conditions" is on in Settings. The start
/// is rounded to about 1 km before it's sent, which is plenty for weather.
enum WeatherService {
    private static let endpoint = URL(string: "https://api.open-meteo.com/v1/forecast")!

    /// Rain (inches) in the last 48 hours that leaves dirt trails muddy.
    static let wetRain48h = 0.10
    /// Rain (inches) in the last 72 hours that leaves dirt trails muddy.
    static let wetRain72h = 0.30
    /// How far ahead the "rain later" chance looks.
    static let lookAhead: TimeInterval = 3 * 3600

    static func conditions(at coordinate: CLLocationCoordinate2D) async throws -> RunConditions {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.2f", coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.2f", coordinate.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,precipitation,weather_code,is_day,wind_speed_10m,snow_depth"),
            URLQueryItem(name: "hourly", value: "precipitation,precipitation_probability"),
            URLQueryItem(name: "past_days", value: "3"),
            URLQueryItem(name: "forecast_days", value: "1"),
            URLQueryItem(name: "temperature_unit", value: "fahrenheit"),
            URLQueryItem(name: "wind_speed_unit", value: "mph"),
            URLQueryItem(name: "precipitation_unit", value: "inch"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
        ]
        let (data, response) = try await URLSession.shared.data(from: components.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try RunConditions(decoding: JSONDecoder().decode(Response.self, from: data), now: .now)
    }

    struct Response: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let apparent_temperature: Double
            let relative_humidity_2m: Double
            let precipitation: Double
            let weather_code: Int
            let is_day: Int
            let wind_speed_10m: Double
            let snow_depth: Double?
        }
        struct Hourly: Decodable {
            let time: [TimeInterval]
            let precipitation: [Double?]
            let precipitation_probability: [Double?]
        }
        let current: Current
        let hourly: Hourly
    }
}

/// What the weather means for a run right now.
struct RunConditions: Equatable {
    enum Ground: Equatable {
        case dry
        /// Raining now, or enough recent rain to leave trails muddy.
        case wet
        /// Snowing now, or snow on the ground.
        case snowy
    }

    let fetchedAt: Date
    let temperatureF: Double
    let feelsLikeF: Double
    let humidity: Double
    let windMph: Double
    let weatherCode: Int
    let isDay: Bool
    /// Rain and melted snow (inches) in the last 48 and 72 hours.
    let rainLast48h: Double
    let rainLast72h: Double
    /// Highest chance (0–100) of rain in the next few hours.
    let rainChanceSoon: Double
    let ground: Ground

    /// Steep stretches are flagged when the ground isn't dry.
    var isSlippery: Bool { ground != .dry }

    init(decoding response: WeatherService.Response, now: Date) {
        let current = response.current
        fetchedAt = now
        temperatureF = current.temperature_2m
        feelsLikeF = current.apparent_temperature
        humidity = current.relative_humidity_2m
        windMph = current.wind_speed_10m
        weatherCode = current.weather_code
        isDay = current.is_day == 1

        let nowSeconds = now.timeIntervalSince1970
        func rain(inLast hours: Double) -> Double {
            zip(response.hourly.time, response.hourly.precipitation).reduce(0) { total, hour in
                let age = nowSeconds - hour.0
                return (0..<hours * 3600).contains(age) ? total + (hour.1 ?? 0) : total
            }
        }
        rainLast48h = rain(inLast: 48)
        rainLast72h = rain(inLast: 72)
        rainChanceSoon = zip(response.hourly.time, response.hourly.precipitation_probability)
            .filter { $0.0 > nowSeconds - 3600 && $0.0 <= nowSeconds + WeatherService.lookAhead }
            .compactMap(\.1)
            .max() ?? 0

        let snowingNow = Self.snowCodes.contains(weatherCode)
        let rainingNow = current.precipitation > 0 || Self.rainCodes.contains(weatherCode)
        if snowingNow || (current.snow_depth ?? 0) > 0 {
            ground = .snowy
        } else if rainingNow || rainLast48h >= WeatherService.wetRain48h || rainLast72h >= WeatherService.wetRain72h {
            ground = .wet
        } else {
            ground = .dry
        }
    }

    #if DEBUG
    /// For testing the wet-weather display on a dry day (`-pretendWet`).
    init(pretendWetAt now: Date) {
        fetchedAt = now
        temperatureF = 48
        feelsLikeF = 45
        humidity = 93
        windMph = 6
        weatherCode = 61
        isDay = true
        rainLast48h = 0.62
        rainLast72h = 0.9
        rainChanceSoon = 70
        ground = .wet
    }
    #endif

    // WMO weather codes (https://open-meteo.com/en/docs, "WMO Weather interpretation codes").
    static let rainCodes: Set<Int> = [51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82, 95, 96, 99]
    static let snowCodes: Set<Int> = [71, 73, 75, 77, 85, 86]

    var summary: String {
        switch weatherCode {
        case 0: isDay ? "Sunny" : "Clear"
        case 1: isDay ? "Mostly sunny" : "Mostly clear"
        case 2: "Partly cloudy"
        case 3: "Cloudy"
        case 45, 48: "Fog"
        case 51, 53, 55: "Drizzle"
        case 56, 57: "Freezing drizzle"
        case 61, 63: "Rain"
        case 65: "Heavy rain"
        case 66, 67: "Freezing rain"
        case 71, 73, 77: "Snow"
        case 75: "Heavy snow"
        case 80, 81: "Showers"
        case 82: "Heavy showers"
        case 85, 86: "Snow showers"
        case 95, 96, 99: "Thunderstorms"
        default: "Unknown"
        }
    }

    /// SF Symbol for the sky right now (use with multicolor rendering).
    var symbolName: String {
        switch weatherCode {
        case 0: isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51, 53, 55, 56, 57: "cloud.drizzle.fill"
        case 61, 63, 66, 67: "cloud.rain.fill"
        case 65, 82: "cloud.heavyrain.fill"
        case 80, 81: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case 71, 73, 75, 77, 85, 86: "cloud.snow.fill"
        case 95, 96, 99: "cloud.bolt.rain.fill"
        default: "cloud.fill"
        }
    }

    /// Why the ground counts as wet or snowy, or `nil` when it's dry.
    var groundNote: String? {
        switch ground {
        case .dry:
            return nil
        case .snowy:
            return "Snow on the ground · steep parts are marked red"
        case .wet:
            let inches = rainLast48h.formatted(.number.precision(.fractionLength(2)))
            let rainingNow = Self.rainCodes.contains(weatherCode)
            let reason = rainingNow ? "Raining now" : "\(inches) in of rain in the last 2 days"
            let steep = UserDefaults.standard.bool(forKey: SettingsKey.useTrailData) ? "steep dirt is" : "steep parts are"
            return "\(reason) · trails may be muddy, \(steep) marked red"
        }
    }
}
