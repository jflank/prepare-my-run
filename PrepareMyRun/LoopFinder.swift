import Foundation
import MapKit
import CoreLocation

/// One candidate running loop that starts and ends at the user's location.
struct RunLoop: Identifiable {
    /// Kept when a loop is saved and reopened, so it's recognized as saved.
    var id = UUID()
    /// Compass direction (degrees) the loop heads out toward.
    let heading: Double
    let coordinates: [CLLocationCoordinate2D]
    /// Real walking distance along the route, in meters.
    let distance: CLLocationDistance
    let metrics: RouteMetrics
    /// Total climb in meters, once looked up (only with the elevation setting on).
    var elevationGain: CLLocationDistance?
    /// Parts of the route steep enough to be slippery when wet, once looked up.
    var steepStretches: [[CLLocationCoordinate2D]]?
    /// Total length of `steepStretches`, in meters.
    var steepDistance: CLLocationDistance = 0
    /// Turns along the loop from Apple Maps' directions, for spoken cues
    /// while the runner learns it. Empty when not known (see `turnsOrGuessed`).
    var turns: [Turn] = []
    /// Fraction of the loop (0–1) inside nearby parks, when parks were looked up.
    var parkFraction: Double?

    /// `turns`, or if there are none, turns worked out from the line's shape.
    var turnsOrGuessed: [Turn] {
        turns.isEmpty ? TurnFinder.turns(fromLine: coordinates) : turns
    }

    /// Grade (up or down) that counts as steep: 10%, or about 1 m of height
    /// every 10 m. A wet dirt trail this steep is easy to slip on.
    static let steepGrade = 0.10

    /// Steep parts (distance along the loop, meters), once elevation is looked up.
    var steepRanges: [ClosedRange<Double>]?
    /// Unpaved parts, from OpenStreetMap, when trail data is on.
    var unpavedRanges: [ClosedRange<Double>]?
    /// Fraction of the loop (0–1) on trails, from OpenStreetMap.
    var trailFraction: Double?
    /// Most common trail surface ("dirt", "gravel").
    var mainSurface: String?
    /// Steep length on pavement, which isn't marked when surfaces are known.
    var steepPavedDistance: CLLocationDistance = 0
    /// Kinds of stretch the runner marked (muddy, too steep) that this loop uses.
    var markedKinds: [StretchKind] = []
    /// A name for routes that aren't compass-direction loops
    /// ("Sawyer Camp Trail out-and-back", "Drawn route").
    var name: String?

    /// Short label for chips: the name, or the compass direction.
    var shortLabel: String { name ?? compassLabel }

    /// Fills in `elevationGain` and `steepStretches` from an elevation profile.
    mutating func apply(_ profile: ElevationService.Profile) {
        elevationGain = profile.gain
        steepRanges = profile.steepStretches(minimumGrade: Self.steepGrade)
        refreshSteepStretches()
    }

    /// Fills in trail share and unpaved parts from OpenStreetMap data.
    mutating func apply(_ trail: TrailInfo) {
        trailFraction = trail.trailFraction
        unpavedRanges = trail.unpavedRanges
        mainSurface = trail.mainSurface
        refreshSteepStretches()
    }

    /// Marks steep parts. When surfaces are known, only unpaved steep parts
    /// are marked, since that's where mud makes you slip; steep pavement is
    /// counted separately.
    private mutating func refreshSteepStretches() {
        guard let steep = steepRanges else { return }
        let marked = unpavedRanges.map { TrailService.intersect(steep, $0) } ?? steep
        let cumulative = RouteGeometry.cumulativeDistances(coordinates)
        steepStretches = marked.map {
            RouteGeometry.slice(coordinates, cumulative: cumulative, from: $0.lowerBound, to: $0.upperBound)
        }
        let length: ([ClosedRange<Double>]) -> Double = { $0.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
        steepDistance = length(marked)
        steepPavedDistance = unpavedRanges == nil ? 0 : length(steep) - steepDistance
    }

    var miles: Double { distance / LoopFinder.metersPerMile }
    var reachMiles: Double { metrics.reach / LoopFinder.metersPerMile }

    var compassLabel: String {
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let index = Int((heading / 45).rounded()) % names.count
        return names[(index + names.count) % names.count]
    }
}

enum LoopFinderError: LocalizedError {
    case throttled

    var errorDescription: String? {
        switch self {
        case .throttled:
            "Apple Maps is limiting how many routes we can ask for. Wait a minute and try again."
        }
    }
}

/// Builds loops by routing a triangle of waypoints through Apple Maps' walking
/// directions, then growing or shrinking the triangle until the real route
/// distance is close to the target.
///
/// Geometry: a long, narrow triangle with its point at the start. Both
/// waypoints are `reach` meters out, `apexAngle` apart, so the run goes out,
/// crosses over, and comes back. Perimeter = 2·reach + 2·reach·sin(apex/2).
/// A narrow triangle gets much farther from home than a fat one for the same
/// distance. Real streets add extra distance (the "detour factor"), which we
/// learn from each route we measure.
@MainActor
final class LoopFinder {
    nonisolated static let metersPerMile = 1609.344

    let targetDistance: CLLocationDistance
    /// Accept a loop if it's within this fraction of the target (0.05 = ±5%).
    let tolerance = 0.05
    let directionCount = 6
    let maxAttemptsPerDirection = 3
    /// When a direction yields no usable loop, try these angles (degrees) off
    /// it, in order, stopping at the first that works. Kept well under half the
    /// spacing between directions (60°) so a retry doesn't copy a neighbor.
    let retryAngleOffsets = [20.0, -20.0]

    /// Reject loops that never get farther than this fraction of the target
    /// distance from the start (they just circle around near home).
    /// For reference: a round 3-mile loop reaches ~0.95 mi (32%),
    /// a straight out-and-back reaches 1.5 mi (50%).
    /// Measured in Belmont: fat triangles reached only 16–26%.
    let minimumReachFraction = 0.25
    private var minimumReach: CLLocationDistance { targetDistance * minimumReachFraction }

    /// Angle between the two waypoints, seen from the start. Smaller = closer
    /// to an out-and-back, farther from home.
    private let apexAngle = 30.0
    private var trianglePerimeterPerRadius: Double {
        2 + 2 * sin(apexAngle / 2 * .pi / 180)
    }
    /// Street distance ÷ straight-line distance. Starts as a guess and is
    /// updated from real routes as we go.
    private var detourFactor = 1.3

    /// Cut dead-end spurs out of each route (see `DeadEndRemover`).
    let removeDeadEnds: Bool
    /// Compass bearings to aim some loops toward (parks, trails), tried
    /// first; the rest of the directions are spread evenly around them.
    var aimBearings: [Double] = []
    /// Parks near the start, for measuring how much of each loop is in one.
    var parks: [Park] = []
    /// Stretches marked closed: loops along one are rejected.
    var closedStretches: [[CLLocationCoordinate2D]] = []
    /// Walls learned from the routes so far in this search (see `WallMap`).
    private var walls: WallMap?
    /// Directions within this many degrees of an aimed one aren't also tried.
    static let aimGap = 30.0

    init(targetMiles: Double, removeDeadEnds: Bool = false) {
        targetDistance = targetMiles * Self.metersPerMile
        self.removeDeadEnds = removeDeadEnds
    }

    /// Finds loops in several directions, calling `onLoop` as each one is found.
    func findLoops(
        from start: CLLocationCoordinate2D,
        onLoop: (RunLoop) -> Void
    ) async throws {
        walls = WallMap(start: start)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-noWalls") { walls = nil }
        #endif
        // Randomize the starting direction so "Find again" gives new loops.
        let spacing = 360.0 / Double(directionCount)
        var offset = Double.random(in: 0..<spacing)
        #if DEBUG
        // Same directions every time, to compare searches.
        if ProcessInfo.processInfo.arguments.contains("-fixedHeadings") { offset = 0 }
        requestCount = 0
        defer { print("[loop] search used \(requestCount) route requests, learned \(walls?.walls.count ?? 0) wall(s)") }
        #endif
        var headings = Array(aimBearings.prefix(directionCount))
        for i in 0..<directionCount where headings.count < directionCount {
            let even = offset + Double(i) * spacing
            if headings.allSatisfy({ ParkFinder.angleBetween($0, even) >= Self.aimGap }) {
                headings.append(even)
            }
        }

        for heading in headings {
            // If the direction itself fails, nudge it to either side before
            // giving up: a slightly different angle often avoids the water,
            // park or dead end that broke it.
            for nudge in [0] + retryAngleOffsets {
                let angle = (heading + nudge + 360).truncatingRemainder(dividingBy: 360)
                #if DEBUG
                if nudge != 0 { print(String(format: "[loop] retrying at %+.0f°", nudge)) }
                #endif
                if let loop = try await findLoopSkippingRouteErrors(from: start, heading: angle) {
                    onLoop(loop)
                    break
                }
            }
        }
    }

    /// Like `findLoop`, but returns nil when there's no route that way (water,
    /// no paths, etc.). Only throttling is thrown, since that ends the search.
    private func findLoopSkippingRouteErrors(
        from start: CLLocationCoordinate2D,
        heading: Double
    ) async throws -> RunLoop? {
        do {
            return try await findLoop(from: start, heading: heading)
        } catch let error as MKError where error.code == .loadingThrottled {
            throw LoopFinderError.throttled
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private func findLoop(from start: CLLocationCoordinate2D, heading: Double) async throws -> RunLoop? {
        var radius = targetDistance / (trianglePerimeterPerRadius * detourFactor)
        var best: RunLoop?

        for _ in 0..<maxAttemptsPerDirection {
            let loop = try await routeTriangle(from: start, heading: heading, radius: radius)

            if best == nil || error(of: loop) < error(of: best!) {
                best = loop
            }
            if error(of: loop) <= tolerance { break }

            // Learn how much the streets stretch this area, then rescale.
            detourFactor = loop.distance / (trianglePerimeterPerRadius * radius)
            radius *= targetDistance / loop.distance
        }

        guard let best, error(of: best) <= tolerance else {
            #if DEBUG
            if let best {
                print(String(format: "[loop] %@ %.2f mi  REJECTED: missed the distance", best.compassLabel, best.miles))
            }
            #endif
            return nil
        }

        if closedStretches.contains(where: { StretchMarking.uses(best.coordinates, $0) }) {
            #if DEBUG
            print("[loop] \(best.compassLabel) REJECTED: uses a stretch marked closed")
            #endif
            return nil
        }
        let closeToHome = best.metrics.reach < minimumReach
        #if DEBUG
        print(String(
            format: "[loop] %@ %.2f mi  reach %.2f mi (%.0f%% of target)  repeated %.0f%%  %@",
            best.compassLabel, best.miles, best.reachMiles,
            best.metrics.reach / targetDistance * 100,
            best.metrics.repeatedFraction * 100,
            closeToHome ? "REJECTED: too close to home" : "ok"
        ))
        #endif
        return closeToHome ? nil : best
    }

    private func error(of loop: RunLoop) -> Double {
        abs(loop.distance - targetDistance) / targetDistance
    }

    private func routeTriangle(
        from start: CLLocationCoordinate2D,
        heading: Double,
        radius: CLLocationDistance
    ) async throws -> RunLoop {
        let walls = self.walls ?? WallMap(start: start)
        guard let waypointA = walls.place(bearing: heading - apexAngle / 2, distance: radius, heading: heading),
              let waypointB = walls.place(bearing: heading + apexAngle / 2, distance: radius, heading: heading)
        else {
            // A wall that can't be crossed is in the way, close to home: skip
            // this direction without asking Apple Maps.
            throw MKError(.directionsNotFound)
        }

        var coordinates: [CLLocationCoordinate2D] = []
        var distance: CLLocationDistance = 0
        var legs: [MKRoute] = []
        for (from, to) in [(start, waypointA), (waypointA, waypointB), (waypointB, start)] {
            let route = try await walkingRoute(from: from, to: to)
            distance += route.distance
            coordinates += route.polyline.coordinates
            legs.append(route)
        }
        learnWalls(legs: legs, waypointA: waypointA, waypointB: waypointB)
        if removeDeadEnds {
            let trimmed = DeadEndRemover.removeSpurs(from: coordinates)
            #if DEBUG
            if trimmed.spurCount > 0 {
                print(String(format: "[loop] removed %d dead end(s), %.0f m", trimmed.spurCount, trimmed.removedDistance))
            }
            #endif
            coordinates = trimmed.coordinates
            distance -= trimmed.removedDistance
        }
        return RunLoop(
            heading: heading,
            coordinates: coordinates,
            distance: distance,
            metrics: RouteAnalysis.metrics(for: coordinates, start: start),
            turns: TurnFinder.turns(from: legs),
            parkFraction: parks.isEmpty ? nil : ParkFinder.parkFraction(of: coordinates, parks: parks)
        )
    }

    /// Notes walls the triangle's legs ran into: waypoints Apple Maps couldn't
    /// reach, and legs from or to the start that had to go a long way round.
    private func learnWalls(legs: [MKRoute], waypointA: CLLocationCoordinate2D, waypointB: CLLocationCoordinate2D) {
        guard walls != nil, legs.count == 3 else { return }
        if let reachedA = legs[0].polyline.coordinates.last {
            walls!.learn(waypoint: waypointA, reached: reachedA)
        }
        if let reachedB = legs[1].polyline.coordinates.last {
            walls!.learn(waypoint: waypointB, reached: reachedB)
        }
        walls!.learn(legFromStart: legs[0], toward: waypointA, reversed: false)
        walls!.learn(legFromStart: legs[2], toward: waypointB, reversed: true)
    }

    private func walkingRoute(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) async throws -> MKRoute {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: a))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: b))
        request.transportType = .walking
        request.requestsAlternateRoutes = false

        // Apple Maps allows roughly 50 direction requests a minute. Space
        // requests out, and if we're throttled anyway, wait and retry.
        for retryDelay in throttleRetryDelays + [nil] {
            try await paceRequests()
            #if DEBUG
            requestCount += 1
            #endif
            do {
                let response = try await MKDirections(request: request).calculate()
                onWaiting?(false)
                guard let route = response.routes.first else {
                    throw MKError(.directionsNotFound)
                }
                return route
            } catch let error as MKError where error.code == .loadingThrottled {
                guard let retryDelay else { throw error }
                onWaiting?(true)
                try await Task.sleep(for: retryDelay)
            }
        }
        throw MKError(.loadingThrottled)
    }

    /// Called with `true` while we're waiting out Apple Maps' rate limit.
    var onWaiting: ((Bool) -> Void)?

    private let throttleRetryDelays: [Duration] = [.seconds(10), .seconds(20), .seconds(30)]
    private let minimumRequestGap: Duration = .milliseconds(700)
    private var lastRequest: ContinuousClock.Instant?
    #if DEBUG
    private var requestCount = 0
    #endif

    private func paceRequests() async throws {
        if let lastRequest {
            let wait = minimumRequestGap - (ContinuousClock.now - lastRequest)
            if wait > .zero {
                try await Task.sleep(for: wait)
            }
        }
        lastRequest = .now
    }

    /// The point `distance` meters from `coordinate` along compass `bearing` (degrees).
    nonisolated static func offset(
        _ coordinate: CLLocationCoordinate2D,
        bearing: Double,
        distance: CLLocationDistance
    ) -> CLLocationCoordinate2D {
        let earthRadius = 6_371_000.0
        let angular = distance / earthRadius
        let theta = bearing * .pi / 180
        let lat1 = coordinate.latitude * .pi / 180
        let lon1 = coordinate.longitude * .pi / 180

        let lat2 = asin(sin(lat1) * cos(angular) + cos(lat1) * sin(angular) * cos(theta))
        let lon2 = lon1 + atan2(
            sin(theta) * sin(angular) * cos(lat1),
            cos(angular) - sin(lat1) * sin(lat2)
        )
        return CLLocationCoordinate2D(latitude: lat2 * 180 / .pi, longitude: lon2 * 180 / .pi)
    }
}

extension MKPolyline {
    var coordinates: [CLLocationCoordinate2D] {
        var result = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: pointCount)
        getCoordinates(&result, range: NSRange(location: 0, length: pointCount))
        return result
    }
}
