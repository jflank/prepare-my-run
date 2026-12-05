import Foundation
import CoreLocation

/// Looks up ground elevation along a route from Open-Meteo's free elevation
/// API (https://open-meteo.com/en/docs/elevation-api), which needs no key.
///
/// Only used when the user turns on "Show elevation gain" in Settings, since
/// it sends points along the route (near the user's start) off the phone.
enum ElevationService {
    /// Distance between points looked up along the route, in meters.
    static let sampleSpacing = 50.0
    /// The API takes up to 100 points per request.
    static let pointsPerRequest = 100
    /// The elevation data is noisy (±3–6 m between neighboring points, from
    /// buildings and trees), so it's smoothed with a moving average over this
    /// many points (~250 m) before adding up the climbs.
    static let smoothingWindow = 5
    private static let endpoint = URL(string: "https://api.open-meteo.com/v1/elevation")!

    struct Response: Decodable {
        let elevation: [Double]
    }

    /// Total climb along the route, in meters.
    static func elevationGain(along coordinates: [CLLocationCoordinate2D]) async throws -> CLLocationDistance {
        let length = zip(coordinates, coordinates.dropFirst()).reduce(0.0) { total, pair in
            total + CLLocation(latitude: pair.0.latitude, longitude: pair.0.longitude)
                .distance(from: CLLocation(latitude: pair.1.latitude, longitude: pair.1.longitude))
        }
        let count = max(Int(length / sampleSpacing) + 1, 2)
        let samples = evenlySpaced(coordinates, count: count)
        guard samples.count > 1 else { return 0 }

        var elevations: [Double] = []
        for start in stride(from: 0, to: samples.count, by: pointsPerRequest) {
            let batch = samples[start..<min(start + pointsPerRequest, samples.count)]
            elevations += try await lookUp(Array(batch))
        }
        #if DEBUG
        print("[elevation] \(samples.count) points, \(Int(length)) m")
        #endif
        return gain(smoothed(elevations))
    }

    private static let rateLimitRetryDelays: [Duration] = [.seconds(15), .seconds(30), .seconds(60)]

    private static func lookUp(_ points: [CLLocationCoordinate2D]) async throws -> [Double] {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: points.map { String(format: "%.5f", $0.latitude) }.joined(separator: ",")),
            URLQueryItem(name: "longitude", value: points.map { String(format: "%.5f", $0.longitude) }.joined(separator: ",")),
        ]
        // Open-Meteo counts each point toward a per-minute limit, so long loops
        // can hit it. On "too many requests", wait and try again.
        var data = Data()
        for retryDelay in rateLimitRetryDelays + [nil] {
            let (body, response) = try await URLSession.shared.data(from: components.url!)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 {
                data = body
                break
            }
            #if DEBUG
            print("[elevation] HTTP \(status)\(retryDelay.map { ", retrying in \($0)" } ?? "")")
            #endif
            guard status == 429, let retryDelay else { throw URLError(.badServerResponse) }
            try await Task.sleep(for: retryDelay)
        }
        let elevations = try JSONDecoder().decode(Response.self, from: data).elevation
        guard elevations.count == points.count else { throw URLError(.cannotParseResponse) }
        return elevations
    }

    /// Sum of every rise along the way (descents don't subtract).
    static func gain(_ elevations: [Double]) -> Double {
        zip(elevations, elevations.dropFirst()).reduce(0) { total, pair in
            total + max(pair.1 - pair.0, 0)
        }
    }

    /// Centered moving average over `smoothingWindow` points.
    static func smoothed(_ elevations: [Double]) -> [Double] {
        let half = smoothingWindow / 2
        return elevations.indices.map { i in
            let window = elevations[max(0, i - half)...min(elevations.count - 1, i + half)]
            return window.reduce(0, +) / Double(window.count)
        }
    }

    /// `count` points spread evenly by distance along the line, including both ends.
    static func evenlySpaced(_ coordinates: [CLLocationCoordinate2D], count: Int) -> [CLLocationCoordinate2D] {
        guard coordinates.count > 1, count > 1 else { return coordinates }
        let locations = coordinates.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
        var cumulative: [Double] = [0]
        for (a, b) in zip(locations, locations.dropFirst()) {
            cumulative.append(cumulative.last! + a.distance(from: b))
        }
        let total = cumulative.last!
        guard total > 0 else { return [coordinates[0]] }

        var result: [CLLocationCoordinate2D] = []
        var segment = 0
        for n in 0..<count {
            let target = total * Double(n) / Double(count - 1)
            while segment < coordinates.count - 2, cumulative[segment + 1] < target { segment += 1 }
            let length = cumulative[segment + 1] - cumulative[segment]
            let t = length > 0 ? min(max((target - cumulative[segment]) / length, 0), 1) : 0
            let a = coordinates[segment], b = coordinates[segment + 1]
            result.append(CLLocationCoordinate2D(
                latitude: a.latitude + (b.latitude - a.latitude) * t,
                longitude: a.longitude + (b.longitude - a.longitude) * t
            ))
        }
        return result
    }

    /// "120 ft", rounded to 10 ft.
    static func feetLabel(_ meters: CLLocationDistance) -> String {
        let feet = (meters * 3.28084 / 10).rounded() * 10
        return "\(Int(feet)) ft"
    }
}
