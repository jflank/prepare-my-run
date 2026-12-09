import Foundation
import MapKit
import CoreLocation

/// A park, nature reserve or hiking spot near the start, from Apple Maps.
/// Its extent is a rough circle: Apple Maps gives a center and, for most
/// parks, a radius that roughly covers it. Nothing leaves the phone beyond
/// the normal Apple Maps search.
struct Park: Equatable {
    let name: String
    let center: CLLocationCoordinate2D
    /// Rough radius of the park, in meters.
    let radius: CLLocationDistance

    static func == (a: Park, b: Park) -> Bool {
        a.name == b.name && a.center.latitude == b.center.latitude && a.center.longitude == b.center.longitude
    }
}

enum ParkFinder {
    /// Parks with no radius from Apple Maps are taken to be this big.
    static let defaultRadius: CLLocationDistance = 150
    /// Clamp radii, since some come back as whole cities.
    static let radiusRange: ClosedRange<CLLocationDistance> = 60...1_500

    /// Parks, nature reserves and hiking spots within `radius` of `center`.
    static func parks(near center: CLLocationCoordinate2D, radius: CLLocationDistance) async -> [Park] {
        let request = MKLocalPointsOfInterestRequest(center: center, radius: min(radius, 20_000))
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.park, .nationalPark, .hiking])
        do {
            let response = try await MKLocalSearch(request: request).start()
            return response.mapItems.map { item in
                let region = item.placemark.region as? CLCircularRegion
                let r = region.map { min(max($0.radius, radiusRange.lowerBound), radiusRange.upperBound) } ?? defaultRadius
                return Park(name: item.name ?? "Park", center: item.placemark.coordinate, radius: r)
            }
        } catch {
            #if DEBUG
            print("[parks] search failed: \(error.localizedDescription)")
            #endif
            return []
        }
    }

    /// Up to `count` compass bearings (degrees) from `start` toward parks whose
    /// center is `minDistance`–`maxDistance` away, biggest parks first, at
    /// least `minimumGap` degrees apart.
    static func bearings(toward parks: [Park], from start: CLLocationCoordinate2D,
                         distance range: ClosedRange<CLLocationDistance>, count: Int, minimumGap: Double = 40) -> [Double] {
        let origin = CLLocation(latitude: start.latitude, longitude: start.longitude)
        var chosen: [Double] = []
        for park in parks.sorted(by: { $0.radius > $1.radius }) {
            let d = origin.distance(from: CLLocation(latitude: park.center.latitude, longitude: park.center.longitude))
            guard range.contains(d) else { continue }
            let b = bearing(from: start, to: park.center)
            guard chosen.allSatisfy({ angleBetween($0, b) >= minimumGap }) else { continue }
            chosen.append(b)
            if chosen.count == count { break }
        }
        return chosen
    }

    /// Fraction (0–1) of the route, sampled every 20 m, inside any park's circle.
    static func parkFraction(of coordinates: [CLLocationCoordinate2D], parks: [Park]) -> Double {
        guard !parks.isEmpty, coordinates.count > 1 else { return 0 }
        let samples = resample(coordinates, every: 20)
        let centers = parks.map { (CLLocation(latitude: $0.center.latitude, longitude: $0.center.longitude), $0.radius) }
        let inside = samples.filter { s in
            let l = CLLocation(latitude: s.latitude, longitude: s.longitude)
            return centers.contains { l.distance(from: $0.0) <= $0.1 }
        }
        return Double(inside.count) / Double(samples.count)
    }

    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    static func angleBetween(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }

    /// Points every `spacing` meters along the line.
    static func resample(_ coordinates: [CLLocationCoordinate2D], every spacing: Double) -> [CLLocationCoordinate2D] {
        let cumulative = RouteGeometry.cumulativeDistances(coordinates)
        guard let total = cumulative.last, total > 0 else { return coordinates }
        return stride(from: 0, through: total, by: spacing).map {
            RouteGeometry.point(coordinates, cumulative: cumulative, at: $0)
        }
    }
}
