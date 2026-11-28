import Foundation
import MapKit
import Observation

/// Where a run starts when it isn't the user's current location.
struct StartPoint: Equatable {
    var name: String
    let coordinate: CLLocationCoordinate2D

    static func == (lhs: StartPoint, rhs: StartPoint) -> Bool {
        lhs.name == rhs.name
            && lhs.coordinate.latitude == rhs.coordinate.latitude
            && lhs.coordinate.longitude == rhs.coordinate.longitude
    }
}

struct AddressSuggestion: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String

    /// Full text to look up, e.g. "123 Main St, Springfield, IL".
    var query: String { subtitle.isEmpty ? title : "\(title), \(subtitle)" }
}

enum AddressSearchError: LocalizedError {
    case notFound

    var errorDescription: String? { "No matching place was found." }
}

/// Type-ahead address/place suggestions plus lookup of the chosen one.
@MainActor
@Observable
final class AddressSearch: NSObject, MKLocalSearchCompleterDelegate {
    var query = "" {
        didSet {
            completer.queryFragment = query
            if query.isEmpty { suggestions = [] }
        }
    }
    private(set) var suggestions: [AddressSuggestion] = []

    @ObservationIgnored private let completer = MKLocalSearchCompleter()
    /// Area to rank results in, if we know where the user is.
    @ObservationIgnored private var biasRegion: MKCoordinateRegion?

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    /// Prefer results near this coordinate (e.g. the user's current location).
    func bias(toward coordinate: CLLocationCoordinate2D) {
        let region = MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: 50_000,
            longitudinalMeters: 50_000
        )
        biasRegion = region
        completer.region = region
    }

    func resolve(_ text: String) async throws -> StartPoint {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = [.address, .pointOfInterest]
        // Only narrow the search when we know where the user is; otherwise
        // MapKit's default region can return a same-named place far away.
        if let biasRegion {
            request.region = biasRegion
        }
        let response = try await MKLocalSearch(request: request).start()
        guard let item = response.mapItems.first else {
            throw AddressSearchError.notFound
        }
        return StartPoint(name: item.name ?? text, coordinate: item.placemark.coordinate)
    }

    // MapKit calls these on the main thread.
    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let items = completer.results.map {
            AddressSuggestion(title: $0.title, subtitle: $0.subtitle)
        }
        MainActor.assumeIsolated {
            suggestions = items
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            suggestions = []
        }
    }
}
