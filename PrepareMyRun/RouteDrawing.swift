import SwiftUI
import MapKit
import CoreLocation
import Observation

/// A route being drawn by hand: waypoints tapped on the map, or a path
/// traced with a finger. Either way it starts and finishes at the start.
@Observable
@MainActor
final class RouteDrawing {
    enum Mode: String, CaseIterable {
        case waypoints = "Waypoints"
        case freehand = "Draw"
    }

    /// A traced path is turned into waypoints this far apart for routing.
    static let strokeWaypointSpacing: CLLocationDistance = 250
    /// At most this many waypoints from a traced path (Apple Maps rate limit).
    static let maximumStrokeWaypoints = 20

    let start: CLLocationCoordinate2D
    var mode: Mode = .waypoints {
        didSet { reroute() }
    }
    /// Tapped waypoints, in order.
    var waypoints: [CLLocationCoordinate2D] = [] {
        didSet { reroute() }
    }
    /// The traced path, as drawn.
    private(set) var stroke: [CLLocationCoordinate2D] = []
    /// Follow walking paths (Apple Maps); off keeps the traced line itself,
    /// for trails Apple Maps doesn't know.
    var snapToPaths = true {
        didSet { reroute() }
    }

    private(set) var route: [CLLocationCoordinate2D] = []
    private(set) var distance: CLLocationDistance = 0
    private(set) var turns: [Turn] = []
    private(set) var isRouting = false
    private(set) var error: String?

    private var legCache: [String: MKRoute] = [:]
    private var routing: Task<Void, Never>?

    init(start: CLLocationCoordinate2D) {
        self.start = start
    }

    func setStroke(_ coordinates: [CLLocationCoordinate2D]) {
        stroke = coordinates
        reroute()
    }

    func undo() {
        switch mode {
        case .waypoints: if !waypoints.isEmpty { waypoints.removeLast() }
        case .freehand: setStroke([])
        }
    }

    func clear() {
        waypoints = []
        setStroke([])
    }

    /// The finished route as a loop to show, save and run.
    func makeLoop() -> RunLoop? {
        guard route.count > 1 else { return nil }
        let far = route.max { a, b in
            CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: start.latitude, longitude: start.longitude))
                < CLLocation(latitude: b.latitude, longitude: b.longitude).distance(from: CLLocation(latitude: start.latitude, longitude: start.longitude))
        } ?? start
        return RunLoop(
            heading: ParkFinder.bearing(from: start, to: far),
            coordinates: route,
            distance: distance,
            metrics: RouteAnalysis.metrics(for: route, start: start),
            turns: turns,
            name: mode == .freehand && !snapToPaths ? "Drawn path" : "Drawn route"
        )
    }

    private func reroute() {
        routing?.cancel()
        error = nil
        let stops: [CLLocationCoordinate2D]
        switch mode {
        case .waypoints:
            stops = waypoints
        case .freehand:
            if !snapToPaths {
                // Keep the drawn line, joined to the start at both ends.
                let line = stroke.isEmpty ? [] : [start] + stroke + [start]
                route = line
                distance = RouteGeometry.length(line)
                turns = []
                isRouting = false
                return
            }
            stops = Self.sample(stroke, every: Self.strokeWaypointSpacing, maximum: Self.maximumStrokeWaypoints)
        }
        guard !stops.isEmpty else {
            route = []
            distance = 0
            turns = []
            isRouting = false
            return
        }
        let all = [start] + stops + [start]
        isRouting = true
        routing = Task {
            do {
                var coordinates: [CLLocationCoordinate2D] = []
                var total: CLLocationDistance = 0
                var legs: [MKRoute] = []
                for (a, b) in zip(all, all.dropFirst()) {
                    let leg = try await self.leg(from: a, to: b)
                    try Task.checkCancellation()
                    coordinates += leg.polyline.coordinates
                    total += leg.distance
                    legs.append(leg)
                }
                route = coordinates
                distance = total
                turns = TurnFinder.turns(from: legs)
            } catch is CancellationError {
                return
            } catch {
                self.error = "Couldn't route between those points: \(error.localizedDescription)"
            }
            isRouting = false
        }
    }

    private func leg(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) async throws -> MKRoute {
        let key = "\(a.latitude),\(a.longitude)>\(b.latitude),\(b.longitude)"
        if let cached = legCache[key] { return cached }
        let route = try await WalkingDirections.route(from: a, to: b)
        legCache[key] = route
        return route
    }

    /// Points every `spacing` meters along a line, thinned to at most `maximum`.
    static func sample(_ line: [CLLocationCoordinate2D], every spacing: CLLocationDistance, maximum: Int) -> [CLLocationCoordinate2D] {
        guard line.count > 1 else { return line }
        let length = RouteGeometry.length(line)
        let step = max(spacing, length / Double(maximum))
        var points = ParkFinder.resample(line, every: step)
        if let last = line.last { points.append(last) }
        return points
    }
}

/// The panel shown while drawing a route.
struct DrawPanel: View {
    @Bindable var drawing: RouteDrawing
    let onUse: (RunLoop) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Picker("Mode", selection: $drawing.mode) {
                ForEach(RouteDrawing.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            Text(hint)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if drawing.mode == .freehand {
                Toggle("Snap to paths", isOn: $drawing.snapToPaths)
                    .font(.subheadline)
            }

            HStack {
                if drawing.isRouting { ProgressView() }
                Text(drawing.distance > 0 ? "\(ContentView.milesLabel(drawing.distance, digits: 2)) round trip" : "No route yet")
                    .font(.headline.monospacedDigit())
                Spacer()
                Button("Undo") { drawing.undo() }
                Button("Clear") { drawing.clear() }
            }
            if let error = drawing.error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }

            HStack(spacing: 12) {
                Button("Cancel", action: onCancel)
                    .buttonStyle(.bordered)
                Button {
                    if let loop = drawing.makeLoop() { onUse(loop) }
                } label: {
                    Text("Use route").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(drawing.route.count < 2 || drawing.isRouting)
            }
            .controlSize(.large)
        }
        .padding()
        .background(.thinMaterial, in: .rect(cornerRadius: 20))
        .padding()
    }

    private var hint: String {
        switch drawing.mode {
        case .waypoints: "Tap the map to add waypoints; drag one to move it, tap it to remove it. The route returns to the start."
        case .freehand: drawing.snapToPaths
            ? "Trace a route with your finger. It's snapped to walkable paths."
            : "Trace a route with your finger. The line you draw is used as is."
        }
    }
}
