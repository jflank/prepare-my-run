import ActivityKit
import Foundation

/// Starts, updates, and ends the run's Live Activity. Updates are skipped
/// until the numbers change enough to show, to stay within iOS's update budget.
@MainActor
final class RunLiveActivity {
    /// Send an update once progress moves this far (the display shows 0.01 mi).
    private static let minimumChange = 0.01

    private var activity: Activity<RunActivityAttributes>?
    private var lastSent: RunActivityAttributes.ContentState?

    func start(totalMiles: Double, directionLabel: String) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            #if DEBUG
            print("[run] Live Activities are turned off for this app")
            #endif
            return
        }
        let state = RunActivityAttributes.ContentState(doneMiles: 0, leftMiles: totalMiles, isFinished: false)
        do {
            activity = try Activity.request(
                attributes: RunActivityAttributes(totalMiles: totalMiles, directionLabel: directionLabel),
                content: ActivityContent(state: state, staleDate: nil)
            )
            lastSent = state
            #if DEBUG
            print("[run] Live Activity started")
            #endif
        } catch {
            #if DEBUG
            print("[run] Live Activity not started: \(error)")
            #endif
        }
    }

    func update(doneMiles: Double, leftMiles: Double, isFinished: Bool, isOffRoute: Bool, detail: String? = nil, detailSymbol: String? = nil) {
        guard let activity else { return }
        let state = RunActivityAttributes.ContentState(doneMiles: doneMiles, leftMiles: leftMiles, isFinished: isFinished, isOffRoute: isOffRoute, detail: detail, detailSymbol: detailSymbol)
        if let lastSent, lastSent.isFinished == isFinished, lastSent.isOffRoute == isOffRoute, lastSent.detail == detail,
           abs(lastSent.doneMiles - doneMiles) < Self.minimumChange {
            return
        }
        lastSent = state
        let id = activity.id
        Task.detached { await Self.find(id)?.update(ActivityContent(state: state, staleDate: nil)) }
    }

    /// Ends the activity. It's removed from the lock screen right away.
    func end() {
        guard let activity else { return }
        self.activity = nil
        let final = lastSent.map { ActivityContent(state: $0, staleDate: nil) }
        let id = activity.id
        Task.detached { await Self.find(id)?.end(final, dismissalPolicy: .immediate) }
    }

    /// `Activity` isn't Sendable, so tasks look it up by id rather than
    /// carrying the instance off the main actor.
    private nonisolated static func find(_ id: String) -> Activity<RunActivityAttributes>? {
        Activity<RunActivityAttributes>.activities.first { $0.id == id }
    }
}
