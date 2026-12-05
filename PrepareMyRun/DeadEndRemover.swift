import Foundation
import CoreLocation

/// Finds and cuts out dead-end spurs: places where a route runs up a street,
/// turns around, and comes straight back the same way. These usually come from
/// a waypoint landing at the end of a street or partway down one.
enum DeadEndRemover {
    /// Resample spacing along the route.
    static let sampleSpacing = 10.0
    /// The way out and the way back must be this close to count as the same street.
    static let sameStreetDistance = 15.0
    /// Near the turnaround, the two sides can be farther apart (a cul-de-sac
    /// circle, or the far side of a wide street); within this of the tip they
    /// aren't required to match.
    static let turnaroundAllowance = 30.0
    /// Shortest and longest spur (one way) that's removed. Longer ones are
    /// treated as a deliberate out-and-back and kept.
    static let minimumSpurLength = 20.0
    static let maximumSpurLength = 400.0

    struct Result {
        let coordinates: [CLLocationCoordinate2D]
        /// Route distance removed, in meters (out and back).
        let removedDistance: CLLocationDistance
        let spurCount: Int
    }

    static func removeSpurs(from coordinates: [CLLocationCoordinate2D]) -> Result {
        guard coordinates.count > 2 else {
            return Result(coordinates: coordinates, removedDistance: 0, spurCount: 0)
        }
        let projection = Projection(origin: coordinates[0])
        let samples = resample(coordinates.map(projection.point))
        let maxSamples = Int(2 * maximumSpurLength / sampleSpacing) + 2
        let minSamples = Int(2 * minimumSpurLength / sampleSpacing)

        var kept: [SIMD2<Double>] = []
        var removedSamples = 0
        var spurCount = 0
        var i = 0
        while i < samples.count {
            kept.append(samples[i])
            // Longest spur starting here: the route comes back to this point
            // after going out and retracing its steps.
            var spurEnd: Int?
            let farthest = min(samples.count - 1, i + maxSamples)
            if farthest > i + minSamples {
                for j in stride(from: farthest, to: i + minSamples, by: -1)
                where distance(samples[i], samples[j]) < sameStreetDistance
                    && isRetrace(samples, from: i, to: j) {
                    spurEnd = j
                    break
                }
            }
            if let spurEnd {
                removedSamples += spurEnd - i
                spurCount += 1
                i = spurEnd + 1
                // The return point duplicates the one just kept.
            } else {
                i += 1
            }
        }

        guard spurCount > 0 else {
            return Result(coordinates: coordinates, removedDistance: 0, spurCount: 0)
        }
        return Result(
            coordinates: kept.map(projection.coordinate),
            removedDistance: Double(removedSamples) * sampleSpacing,
            spurCount: spurCount
        )
    }

    /// True if the stretch from `i` to `j` goes out and comes back the same way.
    private static func isRetrace(_ s: [SIMD2<Double>], from i: Int, to j: Int) -> Bool {
        // The turnaround is the point farthest from where the spur starts.
        var tip = i
        for k in i...j where distance(s[i], s[k]) > distance(s[i], s[tip]) { tip = k }
        guard distance(s[i], s[tip]) >= minimumSpurLength else { return false }

        // Every point on the way out (away from the tip) must have a point on
        // the way back next to it. A loop around a block fails this.
        for k in i..<tip where distance(s[k], s[tip]) > turnaroundAllowance {
            let matched = s[tip...j].contains { distance(s[k], $0) < sameStreetDistance }
            if !matched { return false }
        }
        return true
    }

    /// Points every `sampleSpacing` meters along the line.
    private static func resample(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        var result = [points[0]]
        var carried = 0.0
        for (a, b) in zip(points, points.dropFirst()) {
            let length = distance(a, b)
            guard length > 0 else { continue }
            var t = sampleSpacing - carried
            while t <= length {
                result.append(a + (b - a) * (t / length))
                t += sampleSpacing
            }
            carried = length - (t - sampleSpacing)
        }
        if let last = points.last, distance(result.last!, last) > 1 {
            result.append(last)
        }
        return result
    }

    private static func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let d = a - b
        return (d * d).sum().squareRoot()
    }

    /// Flat x/y meters around an origin; accurate enough over a few miles.
    private struct Projection {
        let origin: CLLocationCoordinate2D
        let metersPerDegreeLat = 110_540.0
        var metersPerDegreeLon: Double { 111_320.0 * cos(origin.latitude * .pi / 180) }

        func point(_ c: CLLocationCoordinate2D) -> SIMD2<Double> {
            SIMD2((c.longitude - origin.longitude) * metersPerDegreeLon,
                  (c.latitude - origin.latitude) * metersPerDegreeLat)
        }

        func coordinate(_ p: SIMD2<Double>) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: origin.latitude + p.y / metersPerDegreeLat,
                                   longitude: origin.longitude + p.x / metersPerDegreeLon)
        }
    }
}
