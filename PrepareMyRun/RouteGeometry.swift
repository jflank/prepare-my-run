import Foundation
import CoreLocation

/// Distances and pieces of a route given as a line of coordinates.
enum RouteGeometry {
    /// Distance from the first point to each point, in meters.
    static func cumulativeDistances(_ coordinates: [CLLocationCoordinate2D]) -> [Double] {
        var cumulative: [Double] = coordinates.isEmpty ? [] : [0]
        for (a, b) in zip(coordinates, coordinates.dropFirst()) {
            let d = CLLocation(latitude: a.latitude, longitude: a.longitude)
                .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
            cumulative.append(cumulative.last! + d)
        }
        return cumulative
    }

    static func length(_ coordinates: [CLLocationCoordinate2D]) -> Double {
        cumulativeDistances(coordinates).last ?? 0
    }

    /// The part of the route between two distances along it, following its bends.
    static func slice(_ coordinates: [CLLocationCoordinate2D], cumulative: [Double], from start: Double, to end: Double) -> [CLLocationCoordinate2D] {
        guard coordinates.count > 1, end > start else { return [] }
        var result = [point(coordinates, cumulative: cumulative, at: start)]
        for (coordinate, distance) in zip(coordinates, cumulative) where distance > start && distance < end {
            result.append(coordinate)
        }
        result.append(point(coordinates, cumulative: cumulative, at: end))
        return result
    }

    /// The point a given distance along the route.
    static func point(_ coordinates: [CLLocationCoordinate2D], cumulative: [Double], at distance: Double) -> CLLocationCoordinate2D {
        guard let next = cumulative.firstIndex(where: { $0 >= distance }) else { return coordinates.last! }
        guard next > 0 else { return coordinates[0] }
        let a = coordinates[next - 1], b = coordinates[next]
        let length = cumulative[next] - cumulative[next - 1]
        let t = length > 0 ? (distance - cumulative[next - 1]) / length : 0
        return CLLocationCoordinate2D(
            latitude: a.latitude + (b.latitude - a.latitude) * t,
            longitude: a.longitude + (b.longitude - a.longitude) * t
        )
    }
}
