import SwiftUI
import SwiftData
import MapKit
import CoreLocation

/// A stretch of path the runner marked after a run: muddy, too steep, or
/// closed. Loops through a closed stretch are skipped; loops through the
/// others are flagged.
@Model
final class BadStretch {
    var id: UUID
    /// `StretchKind` raw value.
    var kind: String
    var latitudes: [Double]
    var longitudes: [Double]
    var markedAt: Date

    init(kind: StretchKind, coordinates: [CLLocationCoordinate2D]) {
        id = UUID()
        self.kind = kind.rawValue
        latitudes = coordinates.map(\.latitude)
        longitudes = coordinates.map(\.longitude)
        markedAt = .now
    }

    var stretchKind: StretchKind { StretchKind(rawValue: kind) ?? .muddy }

    var coordinates: [CLLocationCoordinate2D] {
        zip(latitudes, longitudes).map { CLLocationCoordinate2D(latitude: $0, longitude: $1) }
    }
}

enum StretchKind: String, CaseIterable {
    case muddy, tooSteep, closed

    var label: String {
        switch self {
        case .muddy: "Muddy"
        case .tooSteep: "Too steep"
        case .closed: "Closed"
        }
    }

    var color: Color {
        switch self {
        case .muddy: .brown
        case .tooSteep: .purple
        case .closed: .black
        }
    }
}

enum StretchMarking {
    /// A tap this close to the route picks the stretch around it.
    static let tapDistance: CLLocationDistance = 40
    /// A marked stretch runs this far either side of the tap.
    static let halfLength: CLLocationDistance = 50
    /// A loop "uses" a marked stretch if most of the stretch is within this of it.
    static let overlapDistance: CLLocationDistance = 20

    /// The stretch of `route` around the point nearest `tap`, if the tap
    /// was close enough to the route.
    static func stretch(around tap: CLLocationCoordinate2D, on route: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D]? {
        let cumulative = RouteGeometry.cumulativeDistances(route)
        guard let total = cumulative.last, total > 0 else { return nil }
        let t = CLLocation(latitude: tap.latitude, longitude: tap.longitude)
        var best: (Double, Double)?
        for along in stride(from: 0, through: total, by: 5) {
            let p = RouteGeometry.point(route, cumulative: cumulative, at: along)
            let d = t.distance(from: CLLocation(latitude: p.latitude, longitude: p.longitude))
            if best == nil || d < best!.0 { best = (d, along) }
        }
        guard let best, best.0 <= tapDistance else { return nil }
        return RouteGeometry.slice(route, cumulative: cumulative,
                                   from: max(0, best.1 - halfLength), to: min(total, best.1 + halfLength))
    }

    /// Marked stretches the route runs along (most of their length within
    /// `overlapDistance` of it).
    static func stretches(usedBy route: [CLLocationCoordinate2D], from marked: [BadStretch]) -> [BadStretch] {
        marked.filter { uses(route, $0.coordinates) }
    }

    /// True if `route` runs along most of `stretch`.
    static func uses(_ route: [CLLocationCoordinate2D], _ stretch: [CLLocationCoordinate2D]) -> Bool {
        guard route.count > 1, stretch.count > 1 else { return false }
        let routeSamples = ParkFinder.resample(route, every: 10).map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
        let samples = ParkFinder.resample(stretch, every: 10)
        let near = samples.filter { s in
            let l = CLLocation(latitude: s.latitude, longitude: s.longitude)
            return routeSamples.contains { $0.distance(from: l) <= overlapDistance }
        }
        return Double(near.count) >= Double(samples.count) * 0.6
    }

    /// What a tap on a map means: a new stretch to mark on `route`, or an
    /// existing mark that was tapped.
    static func tap(at c: CLLocationCoordinate2D, route: [CLLocationCoordinate2D]?, marked: [BadStretch]) -> (pending: [CLLocationCoordinate2D]?, mark: BadStretch?) {
        if let mark = marked.first(where: { stretch(around: c, on: $0.coordinates) != nil }) {
            return (nil, mark)
        }
        return (route.flatMap { stretch(around: c, on: $0) }, nil)
    }
}

/// A map showing colored route pieces and marked stretches. Tapping the
/// route marks the stretch around the tap; tapping a marked stretch offers
/// to clear it.
struct MarkableMap: View {
    let lines: [([CLLocationCoordinate2D], Color)]
    /// The whole route, for finding the stretch around a tap.
    let route: [CLLocationCoordinate2D]

    @Environment(\.modelContext) private var modelContext
    @Query private var marked: [BadStretch]
    @State private var pending: [CLLocationCoordinate2D]?
    @State private var tappedMark: BadStretch?

    var body: some View {
        MapReader { proxy in
            Map(initialPosition: .automatic) {
                ForEach(lines.indices, id: \.self) { i in
                    MapPolyline(coordinates: lines[i].0)
                        .stroke(lines[i].1, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                }
                BadStretchOverlay(stretches: marked)
                if let pending {
                    MapPolyline(coordinates: pending)
                        .stroke(.yellow, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                }
            }
            .onTapGesture { point in
                guard let c = proxy.convert(point, from: .local) else { return }
                (pending, tappedMark) = StretchMarking.tap(at: c, route: route, marked: marked)
            }
        }
        .stretchMarkingDialogs(pending: $pending, tappedMark: $tappedMark)
    }
}

/// The dialogs for marking a stretch and clearing a mark.
struct StretchMarkingDialogs: ViewModifier {
    @Binding var pending: [CLLocationCoordinate2D]?
    @Binding var tappedMark: BadStretch?
    @Environment(\.modelContext) private var modelContext

    func body(content: Content) -> some View {
        content
        .confirmationDialog("Mark this stretch", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible) {
            ForEach(StretchKind.allCases, id: \.self) { kind in
                Button(kind.label) {
                    if let pending { modelContext.insert(BadStretch(kind: kind, coordinates: pending)) }
                    try? modelContext.save()
                    pending = nil
                }
            }
        } message: {
            Text("Closed stretches are avoided when finding loops; loops through muddy or steep ones are flagged.")
        }
        .confirmationDialog(tappedMark.map { "Marked \($0.stretchKind.label.lowercased())" } ?? "", isPresented: Binding(get: { tappedMark != nil }, set: { if !$0 { tappedMark = nil } }), titleVisibility: .visible) {
            Button("Clear mark", role: .destructive) {
                if let tappedMark { modelContext.delete(tappedMark) }
                try? modelContext.save()
                tappedMark = nil
            }
        }
    }
}

extension View {
    func stretchMarkingDialogs(pending: Binding<[CLLocationCoordinate2D]?>, tappedMark: Binding<BadStretch?>) -> some View {
        modifier(StretchMarkingDialogs(pending: pending, tappedMark: tappedMark))
    }
}

/// Marked stretches drawn as thick dashed lines in their kind's color.
struct BadStretchOverlay: MapContent {
    let stretches: [BadStretch]

    var body: some MapContent {
        ForEach(stretches) { stretch in
            MapPolyline(coordinates: stretch.coordinates)
                .stroke(stretch.stretchKind.color, style: StrokeStyle(lineWidth: 9, lineCap: .butt, dash: [6, 4]))
        }
    }
}
