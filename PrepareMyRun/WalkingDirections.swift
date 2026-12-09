import Foundation
import MapKit

/// One-off walking routes from Apple Maps, for things other than the loop
/// search (which paces its own requests): a way back mid-run, or the legs
/// between waypoints placed by hand.
enum WalkingDirections {
    static func route(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) async throws -> MKRoute {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: a))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: b))
        request.transportType = .walking
        request.requestsAlternateRoutes = false
        let response = try await MKDirections(request: request).calculate()
        guard let route = response.routes.first else { throw MKError(.directionsNotFound) }
        return route
    }

    /// Walking routes through each stop in turn, joined into one line.
    /// Returns the line, its distance, and each leg's route (for turn steps).
    static func route(through stops: [CLLocationCoordinate2D]) async throws -> (coordinates: [CLLocationCoordinate2D], distance: CLLocationDistance, legs: [MKRoute]) {
        var coordinates: [CLLocationCoordinate2D] = []
        var distance: CLLocationDistance = 0
        var legs: [MKRoute] = []
        for (a, b) in zip(stops, stops.dropFirst()) {
            let leg = try await route(from: a, to: b)
            coordinates += leg.polyline.coordinates
            distance += leg.distance
            legs.append(leg)
        }
        return (coordinates, distance, legs)
    }
}
