import Foundation
import CoreLocation

/// Shape measurements for a loop.
struct RouteMetrics {
    /// Fraction of the route (0–1) that runs over a stretch already covered
    /// earlier in the same run, e.g. the "back" half of an out-and-back.
    let repeatedFraction: Double
    /// Farthest straight-line distance from the start, in meters.
    let reach: CLLocationDistance
}

enum RouteAnalysis {
    /// Resample spacing along the route.
    static let sampleSpacing: Double = 10
    /// Two points closer than this are "the same street".
    static let sameStreetDistance: Double = 15
    /// Ignore matches against the last stretch just run, so a point isn't
    /// counted as repeating the path it's currently on.
    static let minimumPathGap: Double = 60

    static func metrics(for coordinates: [CLLocationCoordinate2D], start: CLLocationCoordinate2D) -> RouteMetrics {
        guard coordinates.count > 1 else {
            return RouteMetrics(repeatedFraction: 0, reach: 0)
        }

        // Project to flat x/y meters around the start; accurate enough over a few miles.
        let metersPerDegreeLat = 110_540.0
        let metersPerDegreeLon = 111_320.0 * cos(start.latitude * .pi / 180)
        func project(_ c: CLLocationCoordinate2D) -> SIMD2<Double> {
            SIMD2((c.longitude - start.longitude) * metersPerDegreeLon,
                  (c.latitude - start.latitude) * metersPerDegreeLat)
        }

        let points = coordinates.map(project)
        let reach = points.map { ($0 * $0).sum().squareRoot() }.max() ?? 0

        // Resample every `sampleSpacing` meters, remembering how far along the path each sample is.
        var samples: [SIMD2<Double>] = [points[0]]
        var pathDistance: [Double] = [0]
        var travelled = 0.0
        var nextSample = sampleSpacing
        for (a, b) in zip(points, points.dropFirst()) {
            let segment = ((b - a) * (b - a)).sum().squareRoot()
            guard segment > 0 else { continue }
            while nextSample <= travelled + segment {
                let t = (nextSample - travelled) / segment
                samples.append(a + (b - a) * t)
                pathDistance.append(nextSample)
                nextSample += sampleSpacing
            }
            travelled += segment
        }

        // A sample "repeats" if it's on top of an earlier part of the route
        // (not just the bit we were on a moment ago).
        let threshold = sameStreetDistance * sameStreetDistance
        var repeated = 0
        for i in samples.indices {
            for j in 0..<i {
                guard pathDistance[i] - pathDistance[j] > minimumPathGap else { break }
                let d = samples[i] - samples[j]
                if (d * d).sum() < threshold {
                    repeated += 1
                    break
                }
            }
        }

        return RouteMetrics(
            repeatedFraction: Double(repeated) / Double(samples.count),
            reach: reach
        )
    }
}
