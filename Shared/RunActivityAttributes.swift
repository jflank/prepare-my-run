import ActivityKit
import Foundation

/// The Live Activity shown on the lock screen and in the Dynamic Island during
/// a run. Shared by the app (which starts and updates it) and the widget
/// extension (which draws it).
struct RunActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Miles covered along the loop.
        var doneMiles: Double
        /// Miles still to go.
        var leftMiles: Double
        var isFinished: Bool
        /// The runner has strayed from the loop.
        var isOffRoute = false
        /// The next turn, when turn directions are on ("Turn left onto Ralston Ave").
        var nextTurn: String?

        var fractionDone: Double {
            let total = doneMiles + leftMiles
            return total > 0 ? min(doneMiles / total, 1) : 0
        }
    }

    /// Loop length in miles.
    var totalMiles: Double
    /// Compass direction the loop heads out, e.g. "NW".
    var directionLabel: String
}
