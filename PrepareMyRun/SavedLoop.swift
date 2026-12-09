import Foundation
import SwiftData
import CoreLocation

/// A loop the user saved, so it can be run again without a new search.
@Model
final class SavedLoop {
    /// Same id as the `RunLoop` it was saved from, so the map can tell it's saved.
    @Attribute(.unique) var id: UUID
    var name: String
    /// The searched start ("Prospect Park"), or nil if the loop started at the
    /// user's location.
    var startName: String?
    var savedAt: Date

    var heading: Double
    /// Route distance in meters.
    var distance: Double
    /// Farthest straight-line distance from the start, in meters.
    var reach: Double
    var repeatedFraction: Double
    /// Total climb in meters, if it was looked up before saving.
    var elevationGain: Double?
    // Stored as two plain arrays; CLLocationCoordinate2D isn't Codable.
    var latitudes: [Double]
    var longitudes: [Double]
    /// Turns along the loop (see `Turn`), as three parallel arrays.
    var turnTexts: [String] = []
    var turnLatitudes: [Double] = []
    var turnLongitudes: [Double] = []
    /// Runs of this loop that got most of the way round. Turn directions
    /// are given on the first `RunTracker.learningRuns` runs.
    var runCount: Int = 0
    /// The runner asked to keep turn directions on for this loop.
    var keepDirections: Bool = false

    /// Speak turns on a run of this loop?
    var givesDirections: Bool { keepDirections || runCount < RunTracker.learningRuns }

    init(loop: RunLoop, startName: String?) {
        id = loop.id
        name = loop.name ?? "\(loop.compassLabel) loop"
        self.startName = startName
        savedAt = .now
        heading = loop.heading
        distance = loop.distance
        reach = loop.metrics.reach
        repeatedFraction = loop.metrics.repeatedFraction
        elevationGain = loop.elevationGain
        latitudes = loop.coordinates.map(\.latitude)
        longitudes = loop.coordinates.map(\.longitude)
        turnTexts = loop.turns.map(\.instruction)
        turnLatitudes = loop.turns.map(\.coordinate.latitude)
        turnLongitudes = loop.turns.map(\.coordinate.longitude)
    }

    var turns: [Turn] {
        guard turnTexts.count == turnLatitudes.count, turnTexts.count == turnLongitudes.count else { return [] }
        return turnTexts.indices.map {
            Turn(coordinate: CLLocationCoordinate2D(latitude: turnLatitudes[$0], longitude: turnLongitudes[$0]),
                 instruction: turnTexts[$0])
        }
    }

    var miles: Double { distance / LoopFinder.metersPerMile }

    var coordinates: [CLLocationCoordinate2D] {
        zip(latitudes, longitudes).map { CLLocationCoordinate2D(latitude: $0, longitude: $1) }
    }

    /// The loop, ready to show on the map and run.
    var runLoop: RunLoop {
        RunLoop(
            id: id,
            heading: heading,
            coordinates: coordinates,
            distance: distance,
            metrics: RouteMetrics(repeatedFraction: repeatedFraction, reach: reach),
            elevationGain: elevationGain,
            turns: turns
        )
    }
}
