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
///
/// The runner can join the loop anywhere: until they first reach it, a fix is
/// matched against the whole route, and if they join partway round, the loop
/// is re-cut to start and finish at that spot.
///
/// If the loop runs up a short dead end and back, and the runner goes straight
/// past its entrance, the dead end is dropped from the loop and its length
/// taken off the total, so miles done and left stay honest.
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

    /// Turn directions are spoken on this many runs of a saved loop.
    nonisolated static let learningRuns = 2
    /// A turn is announced this far before it (about 200 ft).
    static let turnWarningDistance: CLLocationDistance = 60
    /// A turn's point must be this close to the route to be placed on it.
    static let turnMatchDistance: CLLocationDistance = 25

    let loop: RunLoop
    /// Speak each turn a little before it, and show it in the run panel and
    /// on the lock screen. Can be switched during the run.
    var givesDirections: Bool {
        didSet { finishUpdate(distance: distanceFromRoute ?? 0) }
    }
    /// The next turn on the route and how far ahead it is, in meters.
    private(set) var nextTurn: (instruction: String, distance: CLLocationDistance)?
    /// Length of the loop's line, in meters.
    private(set) var totalDistance: CLLocationDistance

    /// Meters covered along the route so far. Never goes backward.
    private(set) var progress: CLLocationDistance = 0
    /// Distance from the latest fix to the nearest point on the route ahead, if known.
    private(set) var distanceFromRoute: CLLocationDistance?
    private(set) var startedAt = Date()
    /// Every usable fix since the run started, for logging the route to Health.
    private(set) var route: [CLLocation] = []

    /// True after the runner has strayed from the loop, until they're back on it.
    private(set) var isOffRoute = false

    var remaining: CLLocationDistance { max(totalDistance - progress, 0) }
    var isFinished: Bool { remaining <= Self.finishDistance }

    /// Joining this far or more from the loop's start re-cuts the loop to
    /// start and finish where the runner joined.
    static let joinPartwayDistance: CLLocationDistance = 50

    private var points: [SIMD2<Double>]
    /// `cumulative[i]` is the route distance from the start to `points[i]`.
    private var cumulative: [Double]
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
    /// Dead ends on the loop (out and back along the same street), in order.
    private var spurs: [DeadEndRemover.Spur]
    private var announcedSkip = false
    /// Turns placed on the route, in order: distance along it, and what to say.
    private var turnAlongs: [(along: Double, instruction: String)] = []
    private var lastAnnouncedTurn = -Double.infinity

    init(loop: RunLoop, givesDirections: Bool = true) {
        self.loop = loop
        self.givesDirections = givesDirections
        let origin = loop.coordinates.first ?? CLLocationCoordinate2D()
        self.origin = origin
        metersPerDegreeLon = 111_320.0 * cos(origin.latitude * .pi / 180)

        let lonScale = metersPerDegreeLon
        let points = loop.coordinates.map {
            SIMD2(($0.longitude - origin.longitude) * lonScale,
                  ($0.latitude - origin.latitude) * Self.metersPerDegreeLat)
        }
        let cumulative = Self.cumulativeDistances(points)
        self.points = points
        self.cumulative = cumulative
        totalDistance = cumulative.last ?? 0
        spurs = DeadEndRemover.findSpurs(in: points)
        turnAlongs = place(loop.turnsOrGuessed, from: 0)
    }

    /// Finds where each turn falls along the route, in order, starting `from`
    /// meters in. Turns that can't be placed are left out.
    private func place(_ turns: [Turn], from start: Double) -> [(along: Double, instruction: String)] {
        var minAlong = start
        return turns.compactMap { turn in
            guard let along = firstClosePoint(to: project(turn.coordinate), from: minAlong) else { return nil }
            minAlong = along
            return (along, turn.instruction)
        }
    }

    /// The first place, at or after `minAlong`, where the route passes within
    /// `turnMatchDistance` of `p`: the closest point of that pass.
    private func firstClosePoint(to p: SIMD2<Double>, from minAlong: Double) -> Double? {
        var best: (distance: Double, along: Double)?
        for i in 0..<max(points.count - 1, 0) where cumulative[i + 1] >= minAlong {
            let a = points[i], ab = points[i + 1] - a
            let segmentLength = cumulative[i + 1] - cumulative[i]
            // Only the part of the segment at or after `minAlong`.
            let tMin = segmentLength > 0 ? min(max((minAlong - cumulative[i]) / segmentLength, 0), 1) : 0
            let t = segmentLength > 0 ? min(max(((p - a) * ab).sum() / (segmentLength * segmentLength), tMin), 1) : 0
            let along = cumulative[i] + t * segmentLength
            let distance = Self.length(p - (a + ab * t))
            if distance <= Self.turnMatchDistance {
                if best == nil || distance < best!.distance { best = (distance, along) }
            } else if best != nil {
                break   // That pass is over.
            }
        }
        return best?.along
    }

    private static func cumulativeDistances(_ points: [SIMD2<Double>]) -> [Double] {
        var cumulative: [Double] = [0]
        for (a, b) in zip(points, points.dropFirst()) {
            cumulative.append(cumulative.last! + length(b - a))
        }
        return cumulative
    }

    /// Re-cuts the loop so it starts and finishes `along` meters into the
    /// original route: that point, on round to the original start, then on
    /// back to that point.
    private func restart(at along: Double) {
        guard let i = cumulative.lastIndex(where: { $0 <= along }), i < points.count - 1 else { return }
        let joinPoint = point(at: along)
        let oldTotal = totalDistance
        turnAlongs = turnAlongs
            .map { ($0.along >= along ? $0.along - along : $0.along + oldTotal - along, $0.instruction) }
            .sorted { $0.0 < $1.0 }
        // The loop's first and last points are both the start, so skip the first.
        points = [joinPoint] + points[(i + 1)...] + points[1..<(i + 1)] + [joinPoint]
        cumulative = Self.cumulativeDistances(points)
        totalDistance = cumulative.last ?? 0
        spurs = DeadEndRemover.findSpurs(in: points)
        #if DEBUG
        print(String(format: "[run] joined the loop %.2f mi in; it now starts and finishes there", miles(along)))
        #endif
    }

    /// The point `along` meters into the route.
    private func point(at along: Double) -> SIMD2<Double> {
        guard let i = cumulative.lastIndex(where: { $0 <= along }), i < points.count - 1 else {
            return along <= 0 ? points[0] : points[points.count - 1]
        }
        let segmentLength = cumulative[i + 1] - cumulative[i]
        let t = segmentLength > 0 ? (along - cumulative[i]) / segmentLength : 0
        return points[i] + (points[i + 1] - points[i]) * t
    }

    /// Cuts a dead end out of the route, joining where it leaves and rejoins.
    /// Returns how much shorter the route got.
    private func drop(_ spur: DeadEndRemover.Spur) -> Double {
        let leave = point(at: spur.start), rejoin = point(at: spur.end)
        let before = points.indices.filter { cumulative[$0] < spur.start }.map { points[$0] }
        let after = points.indices.filter { cumulative[$0] > spur.end }.map { points[$0] }
        points = before + [leave, rejoin] + after
        cumulative = Self.cumulativeDistances(points)
        let removed = totalDistance - (cumulative.last ?? 0)
        totalDistance = cumulative.last ?? 0
        turnAlongs = turnAlongs.compactMap {
            if $0.along <= spur.start { return $0 }
            if $0.along >= spur.end { return ($0.along - removed, $0.instruction) }
            return nil
        }
        spurs = spurs.filter { $0 != spur }.map {
            $0.start >= spur.end ? .init(start: $0.start - removed, end: $0.end - removed) : $0
        }
        return removed
    }

    /// The route being followed, as coordinates: the loop, re-cut if the
    /// runner joined partway, less any dead ends skipped, and with a new way
    /// back if they chose "Head back".
    var routeCoordinates: [CLLocationCoordinate2D] {
        return points.map(coordinate)
    }

    /// Where the runner is now, from the latest fix.
    var currentLocation: CLLocation? { route.last }

    /// Replaces the rest of the route, from where the runner is now, with
    /// `newWay` (which should start near them and end at the finish). Miles
    /// done carry over; miles left follow the new route.
    func replaceRest(with newWay: [CLLocationCoordinate2D], turns newTurns: [Turn] = []) {
        guard newWay.count > 1 else { return }
        let done = points.indices.filter { cumulative[$0] < progress }.map { points[$0] }
        points = done + [point(at: progress)] + newWay.map(project)
        cumulative = Self.cumulativeDistances(points)
        totalDistance = cumulative.last ?? 0
        spurs = DeadEndRemover.findSpurs(in: points).filter { $0.start >= progress }
        turnAlongs = turnAlongs.filter { $0.along <= progress }
            + place(newTurns.isEmpty ? TurnFinder.turns(fromLine: newWay) : newTurns, from: progress)
        isOffRoute = false
        offRouteFixes = 0
        #if DEBUG
        print(String(format: "[run] new way back: loop now %.2f mi, %.2f left", miles(totalDistance), miles(remaining)))
        #endif
        voice.say("New route. \(Self.spokenMiles(miles(remaining))) to go.")
        lastAnnouncedTurn = progress
        finishUpdate(distance: distanceFromRoute ?? 0)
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
        route.append(location)
        guard points.count > 1 else { return }

        let p = project(location.coordinate)
        // Until the runner reaches the loop, any part of it is fair game.
        let windowStart = hasJoinedRoute ? progress - Self.lookBehind : -.infinity
        var windowEnd = hasJoinedRoute ? progress + Self.lookAhead : .infinity
        // Look past any dead end ahead by its length too, so running past its
        // entrance finds the route where the dead end rejoins it.
        for spur in spurs where spur.midpoint > progress && spur.start <= windowEnd {
            windowEnd += spur.length
        }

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
            if !hasJoinedRoute {
                hasJoinedRoute = true
                if bestAlong >= Self.joinPartwayDistance {
                    restart(at: bestAlong)
                    progress = 0
                    return finishUpdate(distance: bestDistance)
                }
            }
            let along = bestAlong > progress ? dropSkippedSpurs(before: bestAlong) : bestAlong
            progress = min(max(progress, along), totalDistance)
        }
        finishUpdate(distance: bestDistance)
    }

    /// Progress is about to move to `along`. Any dead end between here and
    /// there that the runner didn't go at least halfway up was skipped: cut it
    /// out of the loop. Returns `along` on the shortened route.
    private func dropSkippedSpurs(before along: Double) -> Double {
        let skipped = spurs.filter { $0.midpoint > progress && $0.end <= along }
        guard !skipped.isEmpty else { return along }
        var along = along
        // A few steps up the dead end and back don't count once it's gone.
        progress = min(progress, skipped[0].start)
        // Latest first, so the earlier ones' positions don't move.
        for spur in skipped.reversed() {
            along -= drop(spur)
            #if DEBUG
            print(String(format: "[run] skipped a %.0f m dead end at %.2f mi; loop now %.2f mi", spur.length, miles(spur.start), miles(totalDistance)))
            #endif
        }
        if !announcedSkip {
            announcedSkip = true
            voice.say("Skipped a dead end. \(Self.spokenMiles(miles(max(totalDistance - along, 0)))) to go.")
        }
        return along
    }

    private func finishUpdate(distance bestDistance: CLLocationDistance) {
        checkOffRoute(distance: bestDistance)
        announceProgress()
        announceTurn()
        liveActivity.update(doneMiles: miles(progress), leftMiles: miles(remaining), isFinished: isFinished,
                            isOffRoute: isOffRoute,
                            detail: givesDirections ? nextTurn.map { "Next: \($0.instruction)" } : nil,
                            detailSymbol: "arrow.turn.up.right")
    }

    /// Keeps `nextTurn` current, and with directions on, says each turn once
    /// as it comes within `turnWarningDistance`.
    private func announceTurn() {
        guard hasJoinedRoute, !isFinished,
              let next = turnAlongs.first(where: { $0.along > progress + 5 }) else {
            nextTurn = nil
            return
        }
        let ahead = next.along - progress
        nextTurn = (next.instruction, ahead)
        guard givesDirections, !isOffRoute, ahead <= Self.turnWarningDistance, next.along > lastAnnouncedTurn else { return }
        lastAnnouncedTurn = next.along
        voice.say(TurnFinder.spoken(next.instruction, inMeters: ahead))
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

    private func coordinate(_ p: SIMD2<Double>) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: origin.latitude + p.y / Self.metersPerDegreeLat,
                               longitude: origin.longitude + p.x / metersPerDegreeLon)
    }

    private func project(_ c: CLLocationCoordinate2D) -> SIMD2<Double> {
        SIMD2((c.longitude - origin.longitude) * metersPerDegreeLon,
              (c.latitude - origin.latitude) * Self.metersPerDegreeLat)
    }

    private static func length(_ v: SIMD2<Double>) -> Double {
        (v * v).sum().squareRoot()
    }
}
