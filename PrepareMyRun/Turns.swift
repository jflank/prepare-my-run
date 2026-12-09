import Foundation
import MapKit
import CoreLocation

/// A turn to announce during a run: where it is and what to say.
struct Turn: Equatable {
    let coordinate: CLLocationCoordinate2D
    /// "Turn left onto Ralston Ave"
    let instruction: String

    static func == (a: Turn, b: Turn) -> Bool {
        a.instruction == b.instruction
            && a.coordinate.latitude == b.coordinate.latitude
            && a.coordinate.longitude == b.coordinate.longitude
    }
}

enum TurnFinder {
    /// Turns from Apple Maps' steps for each leg of a route. Skips the
    /// "start on" step that opens each leg and the "arrive at destination"
    /// step that ends it (legs meet at waypoints, which aren't places the
    /// runner stops or turns), and empty ones.
    static func turns(from legs: [MKRoute]) -> [Turn] {
        legs.flatMap { leg in
            leg.steps.compactMap { step -> Turn? in
                let text = step.instructions.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty,
                      !text.localizedCaseInsensitiveContains("destination"),
                      !text.localizedCaseInsensitiveContains("arrive"),
                      // Each leg opens with "Start on X" / "Head north on X":
                      // not a turn, just where the leg begins.
                      !text.hasPrefix("Start on"), !text.hasPrefix("Head "),
                      let first = step.polyline.coordinates.first
                else { return nil }
                return Turn(coordinate: first, instruction: text)
            }
        }
    }

    /// Resample spacing for finding turns in a bare line.
    static let sampleSpacing = 10.0
    /// Headings are compared this far before and after each point.
    static let lookDistance = 20.0
    /// A change of direction at least this big (degrees) is a turn.
    static let minimumTurnAngle = 50.0
    /// Turns this close to the start or finish aren't announced.
    static let endAllowance = 30.0

    /// Turns worked out from the shape of a line, for routes with no Apple
    /// steps (loops saved before steps were kept, or drawn by hand): a sharp
    /// change of direction. Says only "Turn left" or "Turn right", since the
    /// line has no street names.
    static func turns(fromLine coordinates: [CLLocationCoordinate2D]) -> [Turn] {
        guard coordinates.count > 2 else { return [] }
        let origin = coordinates[0]
        let lonScale = 111_320.0 * cos(origin.latitude * .pi / 180), latScale = 110_540.0
        let points = coordinates.map {
            SIMD2(($0.longitude - origin.longitude) * lonScale, ($0.latitude - origin.latitude) * latScale)
        }
        // Resample evenly.
        var samples = [points[0]]
        var carried = 0.0
        for (a, b) in zip(points, points.dropFirst()) {
            let d = length(b - a)
            guard d > 0 else { continue }
            var t = sampleSpacing - carried
            while t <= d {
                samples.append(a + (b - a) * (t / d))
                t += sampleSpacing
            }
            carried = d - (t - sampleSpacing)
        }
        let k = Int(lookDistance / sampleSpacing)
        let skip = Int(endAllowance / sampleSpacing)
        guard samples.count > 2 * k + 2 * skip else { return [] }

        var turns: [Turn] = []
        var i = max(k, skip)
        while i < samples.count - max(k, skip) {
            let before = samples[i] - samples[i - k], after = samples[i + k] - samples[i]
            let angle = signedAngle(from: before, to: after)
            if abs(angle) >= minimumTurnAngle {
                // Take the sharpest point of this bend.
                var best = i, bestAngle = angle
                var j = i + 1
                while j < samples.count - max(k, skip) {
                    let a = signedAngle(from: samples[j] - samples[j - k], to: samples[j + k] - samples[j])
                    guard abs(a) >= minimumTurnAngle, a.sign == angle.sign else { break }
                    if abs(a) > abs(bestAngle) { best = j; bestAngle = a }
                    j += 1
                }
                let p = samples[best]
                let text = abs(bestAngle) > 150 ? "Turn around" : (bestAngle > 0 ? "Turn left" : "Turn right")
                turns.append(Turn(
                    coordinate: CLLocationCoordinate2D(latitude: origin.latitude + p.y / latScale,
                                                       longitude: origin.longitude + p.x / lonScale),
                    instruction: text))
                i = j + k
            } else {
                i += 1
            }
        }
        return turns
    }

    /// Degrees from one direction to another, positive = counterclockwise (left).
    private static func signedAngle(from a: SIMD2<Double>, to b: SIMD2<Double>) -> Double {
        let cross = a.x * b.y - a.y * b.x
        let dot = (a * b).sum()
        return atan2(cross, dot) * 180 / .pi
    }

    private static func length(_ v: SIMD2<Double>) -> Double { (v * v).sum().squareRoot() }

    /// "In 200 feet, turn left onto Ralston Ave"
    static func spoken(_ instruction: String, inMeters meters: Double) -> String {
        let feet = max(50, (meters * 3.28084 / 50).rounded() * 50)
        let lowered = instruction.prefix(1).lowercased() + instruction.dropFirst()
        return "In \(Int(feet)) feet, \(lowered)"
    }
}
