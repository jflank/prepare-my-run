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

    let loop: RunLoop
    /// Length of the loop's line, in meters.
    let totalDistance: CLLocationDistance

    /// Meters covered along the route so far. Never goes backward.
    private(set) var progress: CLLocationDistance = 0
    /// Distance from the latest fix to the nearest point on the route ahead, if known.
    private(set) var distanceFromRoute: CLLocationDistance?
    private(set) var startedAt = Date()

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
    }

    /// Matches one fix to the route and advances progress if it's on it.
    func record(_ location: CLLocation) {
        // Very inaccurate fixes (e.g. cell-tower only) would move progress wrongly.
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 65 else { return }
        guard points.count > 1 else { return }

        let p = project(location.coordinate)
        let windowStart = progress - Self.lookBehind
        let windowEnd = progress + Self.lookAhead

        var bestDistance = Double.infinity
        var bestAlong = progress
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

            let d = Self.length(p - (a + ab * t))
            if d < bestDistance {
                bestDistance = d
                bestAlong = along
            }
        }

        distanceFromRoute = bestDistance.isFinite ? bestDistance : nil
        if bestDistance <= Self.maxMatchDistance {
            progress = min(max(progress, bestAlong), totalDistance)
        }
        liveActivity.update(doneMiles: miles(progress), leftMiles: miles(remaining), isFinished: isFinished)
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
