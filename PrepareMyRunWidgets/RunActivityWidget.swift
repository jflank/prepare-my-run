import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PrepareMyRunWidgets: WidgetBundle {
    var body: some Widget {
        RunActivityWidget()
    }
}

/// Miles done and left during a run, on the lock screen and in the Dynamic Island.
struct RunActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RunActivityAttributes.self) { context in
            LockScreenView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Stat(title: "Done", miles: state.doneMiles)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Stat(title: "Left", miles: state.leftMiles)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ProgressView(value: state.fractionDone)
                        .tint(.green)
                }
            } compactLeading: {
                Image(systemName: state.isFinished ? "checkmark.circle.fill" : "figure.run")
                    .foregroundStyle(.green)
            } compactTrailing: {
                Text("\(state.leftMiles, format: .number.precision(.fractionLength(2))) mi")
                    .monospacedDigit()
            } minimal: {
                Image(systemName: state.isFinished ? "checkmark.circle.fill" : "figure.run")
                    .foregroundStyle(.green)
            }
        }
    }
}

private struct LockScreenView: View {
    let attributes: RunActivityAttributes
    let state: RunActivityAttributes.ContentState

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label(
                    state.isFinished ? "Loop complete" : "\(attributes.directionLabel) loop · \(attributes.totalMiles.formatted(.number.precision(.fractionLength(1)))) mi",
                    systemImage: state.isFinished ? "checkmark.circle.fill" : "figure.run"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)
                Spacer()
            }
            HStack {
                Stat(title: "Done", miles: state.doneMiles)
                Spacer()
                Stat(title: "Left", miles: state.leftMiles)
            }
            ProgressView(value: state.fractionDone)
                .tint(.green)
        }
        .padding()
        .foregroundStyle(.white)
    }
}

private struct Stat: View {
    let title: String
    let miles: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(miles, format: .number.precision(.fractionLength(2))) mi")
                .font(.title2.bold().monospacedDigit())
        }
    }
}
