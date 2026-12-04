import Foundation
import CoreLocation
import Observation

/// Follows the runner along a chosen loop and reports how far along it they are.
///
/// Progress is measured along the route, not by GPS odometer: each location fix
/// is matched to the nearest point on the loop's line. To cope with stretches
/// the loop runs twice (out-and-back sections, and the finish passing the
/// start), a fix is only matched against the part of the route a little behind
/// to a little ahead of the current progress, so it can't jump to the other side.
@Observable
@MainActor
final class RunTracker {
    /// A fix farther than this from the route doesn't move progress.
    static let maxMatchDistance: CLLocationDistance = 50
    /// How far ahead of current progress a fix may be matched. Covers a GPS
    /// gap or a short cut without letting progress leap across the loop.
    static let lookAhead: CLLocationDistance = 400
    /// How far behind current progress a fix may be matched (GPS jitter).
    static let lookBehind: CLLocationDistance = 30
    /// Within this of the end counts as finished.
    static let finishDistance: CLLocationDistance = 25
    /// Parts of the route this close to each other count as the same street
    /// when choosing which one a fix belongs to.
    static let sameStreetTolerance: CLLocationDistance = 15
    /// Back within this of the route clears an off-route warning. Lower than
    /// `maxMatchDistance` so the warning doesn't flicker at the edge.
    static let backOnRouteDistance: CLLocationDistance = 30
    /// Fixes in a row beyond `maxMatchDistance` before warning (one bad fix isn't enough).
    static let offRouteFixesNeeded = 2

    let loop: RunLoop
    /// Length of the loop's line, in meters.
    let totalDistance: CLLocationDistance

    /// Meters covered along the route so far. Never goes backward.
    private(set) var progress: CLLocationDistance = 0
    /// Distance from the latest fix to the nearest point on the route ahead, if known.
    private(set) var distanceFromRoute: CLLocationDistance?
    private(set) var startedAt = Date()

    /// True after the runner has strayed from the loop, until they're back on it.
    private(set) var isOffRoute = false

    var remaining: CLLocationDistance { max(totalDistance - progress, 0) }
    var isFinished: Bool { remaining <= Self.finishDistance }

    private let points: [SIMD2<Double>]
    /// `cumulative[i]` is the route distance from the start to `points[i]`.
    private let cumulative: [Double]
    private let origin: CLLocationCoordinate2D
    private let metersPerDegreeLon: Double
    private static let metersPerDegreeLat = 110_540.0

    private var updates: Task<Void, Never>?
    /// Keeps location updates coming while the phone is locked or the app is
    /// in the background, using only "While Using" permission. iOS shows the
    /// blue location pill while it's active.
    private var backgroundSession: CLBackgroundActivitySession?
    /// Miles done and left on the lock screen and in the Dynamic Island.
    private let liveActivity = RunLiveActivity()
    private let voice = RunVoice()
    /// Off-route warnings only start once the runner has reached the loop.
    private var hasJoinedRoute = false
    private var offRouteFixes = 0
    /// Whole miles already announced.
    private var announcedMiles = 0
    private var announcedFinish = false

    init(loop: RunLoop) {
        self.loop = loop
        let origin = loop.coordinates.first ?? CLLocationCoordinate2D()
        self.origin = origin
        metersPerDegreeLon = 111_320.0 * cos(origin.latitude * .pi / 180)

        let lonScale = metersPerDegreeLon
        points = loop.coordinates.map {
            SIMD2(($0.longitude - origin.longitude) * lonScale,
                  ($0.latitude - origin.latitude) * Self.metersPerDegreeLat)
        }
        var cumulative: [Double] = [0]
        for (a, b) in zip(points, points.dropFirst()) {
            cumulative.append(cumulative.last! + Self.length(b - a))
        }
        self.cumulative = cumulative
        totalDistance = cumulative.last ?? 0
    }

    /// Starts listening for location fixes. Call `stop()` to end.
    func start() {
        startedAt = Date()
        updates?.cancel()
        // Must be created while the app is in the foreground.
        backgroundSession = CLBackgroundActivitySession()
        liveActivity.start(totalMiles: miles(totalDistance), directionLabel: loop.compassLabel)
        updates = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.fitness) {
                    guard let self, !Task.isCancelled else { return }
                    if let location = update.location {
                        self.record(location)
                    }
                }
            } catch {}
        }
    }

    func stop() {
        updates?.cancel()
        updates = nil
        backgroundSession?.invalidate()
        backgroundSession = nil
        liveActivity.end()
        voice.stop()
    }

    /// Matches one fix to the route and advances progress if it's on it.
    func record(_ location: CLLocation) {
        // Very inaccurate fixes (e.g. cell-tower only) would move progress wrongly.
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 65 else { return }
        guard points.count > 1 else { return }

        let p = project(location.coordinate)
        let windowStart = progress - Self.lookBehind
        let windowEnd = progress + Self.lookAhead

        // Nearest point on each segment in the window: (distance from fix, distance along route).
        var candidates: [(distance: Double, along: Double)] = []
        for i in 0..<(points.count - 1) {
            // Skip segments entirely outside the window.
            if cumulative[i + 1] < windowStart { continue }
            if cumulative[i] > windowEnd { break }

            let a = points[i], b = points[i + 1]
            let ab = b - a
            let segmentLength = cumulative[i + 1] - cumulative[i]
            let t = segmentLength > 0 ? min(max(((p - a) * ab).sum() / (segmentLength * segmentLength), 0), 1) : 0
            let along = cumulative[i] + t * segmentLength
            guard along >= windowStart, along <= windowEnd else { continue }

            candidates.append((Self.length(p - (a + ab * t)), along))
        }

        // Where the loop runs along the same street twice (a dead-end spur, an
        // out-and-back), the fix is equally close to both passes. Take the
        // earliest, so progress doesn't skip ahead to the way back.
        let bestDistance = candidates.map(\.distance).min() ?? .infinity
        let bestAlong = candidates
            .filter { $0.distance <= bestDistance + Self.sameStreetTolerance }
            .map(\.along)
            .min() ?? progress

        distanceFromRoute = bestDistance.isFinite ? bestDistance : nil
        if bestDistance <= Self.maxMatchDistance {
            progress = min(max(progress, bestAlong), totalDistance)
            hasJoinedRoute = true
        }
        checkOffRoute(distance: bestDistance)
        announceProgress()
        liveActivity.update(doneMiles: miles(progress), leftMiles: miles(remaining), isFinished: isFinished, isOffRoute: isOffRoute)
    }

    private func checkOffRoute(distance: CLLocationDistance) {
        guard hasJoinedRoute, !isFinished else {
            isOffRoute = false
            return
        }
        if distance > Self.maxMatchDistance {
            offRouteFixes += 1
            if !isOffRoute, offRouteFixes >= Self.offRouteFixesNeeded {
                isOffRoute = true
                #if DEBUG
                print(String(format: "[run] off route at %.2f mi, %.0f m from the loop", miles(progress), distance))
                #endif
                voice.buzz()
                voice.say("Off route. Head back to the loop.")
            }
        } else {
            offRouteFixes = 0
            if isOffRoute, distance <= Self.backOnRouteDistance {
                isOffRoute = false
                voice.say("Back on route.")
            }
        }
    }

    /// "1 mile done, 2 to go" at each whole mile, then "Loop complete".
    private func announceProgress() {
        if isFinished {
            if !announcedFinish {
                announcedFinish = true
                voice.say("Loop complete. \(Self.spokenMiles(miles(totalDistance))). Nice run!")
            }
            return
        }
        let wholeMiles = Int(miles(progress))
        guard wholeMiles > announcedMiles else { return }
        announcedMiles = wholeMiles
        voice.say("\(Self.spokenMiles(Double(wholeMiles))) done, \(Self.spokenMiles(miles(remaining))) to go.")
    }

    /// "1 mile", "2 miles", "1.5 miles": one decimal at most, for speaking.
    static func spokenMiles(_ miles: Double) -> String {
        let rounded = (miles * 10).rounded() / 10
        return "\(rounded.formatted()) \(rounded == 1 ? "mile" : "miles")"
    }

    private func miles(_ meters: CLLocationDistance) -> Double {
        meters / LoopFinder.metersPerMile
    }

    private func project(_ c: CLLocationCoordinate2D) -> SIMD2<Double> {
        SIMD2((c.longitude - origin.longitude) * metersPerDegreeLon,
              (c.latitude - origin.latitude) * Self.metersPerDegreeLat)
    }

    private static func length(_ v: SIMD2<Double>) -> Double {
        (v * v).sum().squareRoot()
    }
}
