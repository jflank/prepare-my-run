import SwiftUI
import CoreLocation

/// A named trail near the start, from OpenStreetMap: all its pieces.
struct NamedTrail: Identifiable {
    var id: String { name }
    let name: String
    let ways: [TrailWay]
    /// Total length of all its pieces, in meters.
    let length: CLLocationDistance
    /// Straight-line distance from the start to its nearest point.
    let distanceFromStart: CLLocationDistance
    let surface: String?
}

/// Builds runs that go out along a trail and come back the same way, for
/// trails where loops often don't exist.
enum TrailOutAndBack {
    /// Pieces of a trail whose ends are this close are joined.
    static let joinDistance = 3.0
    /// The start counts as on the trail if this close; otherwise walking
    /// directions get there first.
    static let onTrailDistance = 30.0
    /// Out-and-backs with less trail than this each way aren't worth offering.
    static let minimumTrailLength = 200.0

    /// Named trails within `maxDistance` of `start`, nearest first.
    static func trails(in area: TrailArea, near start: CLLocationCoordinate2D, maxDistance: CLLocationDistance) -> [NamedTrail] {
        let origin = CLLocation(latitude: start.latitude, longitude: start.longitude)
        let groups = Dictionary(grouping: area.ways.filter { $0.isTrail && $0.name != nil }, by: { $0.name! })
        return groups.compactMap { name, ways in
            let length = ways.reduce(0) { $0 + RouteGeometry.length($1.coordinates) }
            let nearest = ways.flatMap(\.coordinates)
                .map { origin.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) }
                .min() ?? .infinity
            guard nearest <= maxDistance, length >= minimumTrailLength else { return nil }
            let surfaces = Dictionary(grouping: ways.compactMap(\.surface), by: { $0 }).mapValues(\.count)
            return NamedTrail(name: name, ways: ways, length: length, distanceFromStart: nearest,
                              surface: surfaces.max { $0.value < $1.value }?.key.replacingOccurrences(of: "_", with: " "))
        }
        .sorted { $0.distanceFromStart < $1.distanceFromStart }
    }

    /// Out along `trail` from the point nearest `start` and back, about
    /// `targetDistance` in all (shorter if the trail runs out). Walks to the
    /// trail first if the start isn't on it.
    @MainActor
    static func run(on trail: NamedTrail, from start: CLLocationCoordinate2D, targetDistance: CLLocationDistance) async throws -> RunLoop? {
        let origin = CLLocation(latitude: start.latitude, longitude: start.longitude)
        let chain = longestChain(of: trail.ways, near: start)
        guard chain.count > 1 else { return nil }
        let distances = chain.map { origin.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) }
        let k = distances.indices.min { distances[$0] < distances[$1] }!

        var approach: [CLLocationCoordinate2D] = [start]
        var approachDistance: CLLocationDistance = 0
        if distances[k] > onTrailDistance {
            let route = try await WalkingDirections.route(from: start, to: chain[k])
            approach = route.polyline.coordinates
            approachDistance = route.distance
        }
        let budget = targetDistance / 2 - approachDistance
        guard budget >= minimumTrailLength else { return nil }

        // Head the way with more trail.
        let ahead = Array(chain[k...]), behind = Array(chain[...k].reversed())
        let way = RouteGeometry.length(ahead) >= RouteGeometry.length(behind) ? ahead : behind
        let cumulative = RouteGeometry.cumulativeDistances(way)
        let along = min(budget, cumulative.last ?? 0)
        guard along >= minimumTrailLength else { return nil }
        let out = approach + RouteGeometry.slice(way, cumulative: cumulative, from: 0, to: along)
        let coordinates = out + out.reversed().dropFirst()
        let far = out.max {
            origin.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))
                < origin.distance(from: CLLocation(latitude: $1.latitude, longitude: $1.longitude))
        } ?? start
        return RunLoop(
            heading: ParkFinder.bearing(from: start, to: far),
            coordinates: coordinates,
            distance: 2 * (approachDistance + along),
            metrics: RouteAnalysis.metrics(for: coordinates, start: start),
            name: "\(trail.name) out-and-back"
        )
    }

    /// Joins a trail's pieces end to end, starting from the piece nearest
    /// `start` and growing both ways.
    static func longestChain(of ways: [TrailWay], near start: CLLocationCoordinate2D) -> [CLLocationCoordinate2D] {
        let origin = CLLocation(latitude: start.latitude, longitude: start.longitude)
        func d(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
        }
        var remaining = ways.map(\.coordinates)
        guard let firstIndex = remaining.indices.min(by: { a, b in
            remaining[a].map { origin.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) }.min()!
                < remaining[b].map { origin.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) }.min()!
        }) else { return [] }
        var chain = remaining.remove(at: firstIndex)
        var grew = true
        while grew {
            grew = false
            for (i, piece) in remaining.enumerated() {
                if d(chain.last!, piece.first!) <= joinDistance { chain += piece.dropFirst() }
                else if d(chain.last!, piece.last!) <= joinDistance { chain += piece.reversed().dropFirst() }
                else if d(chain.first!, piece.last!) <= joinDistance { chain = piece.dropLast() + chain }
                else if d(chain.first!, piece.first!) <= joinDistance { chain = piece.reversed().dropLast() + chain }
                else { continue }
                remaining.remove(at: i)
                grew = true
                break
            }
        }
        return chain
    }
}

/// Sheet listing trails near the start to run out and back on.
struct TrailPickerView: View {
    let trails: [NamedTrail]
    let onPick: (NamedTrail) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(trails) { trail in
                Button {
                    onPick(trail)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trail.name).font(.headline)
                        Text([
                            "\(ContentView.milesLabel(trail.length)) of trail",
                            "\(ContentView.milesLabel(trail.distanceFromStart)) away",
                            trail.surface,
                        ].compactMap { $0 }.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .overlay {
                if trails.isEmpty {
                    ContentUnavailableView("No named trails nearby", systemImage: "figure.hiking",
                                           description: Text("OpenStreetMap has no named trails within reach of this start."))
                }
            }
            .navigationTitle("Trail Out-and-Back")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}
