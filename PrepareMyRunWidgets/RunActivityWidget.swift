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
                    VStack(spacing: 6) {
                        if let detail = state.detail, !state.isFinished {
                            Label(detail, systemImage: state.detailSymbol ?? "figure.run")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        ProgressView(value: state.fractionDone)
                            .tint(.green)
                    }
                }
            } compactLeading: {
                StatusIcon(state: state)
            } compactTrailing: {
                Text("\(state.leftMiles, format: .number.precision(.fractionLength(2))) mi")
                    .monospacedDigit()
            } minimal: {
                StatusIcon(state: state)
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
                Label(title, systemImage: StatusIcon.symbol(for: state))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(StatusIcon.color(for: state))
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

    private var title: String {
        if state.isFinished { return "Loop complete" }
        if state.isOffRoute { return "Off route · head back to the loop" }
        if let detail = state.detail { return detail }
        return "\(attributes.directionLabel) loop · \(attributes.totalMiles.formatted(.number.precision(.fractionLength(1)))) mi"
    }
}

private struct StatusIcon: View {
    let state: RunActivityAttributes.ContentState

    var body: some View {
        Image(systemName: Self.symbol(for: state))
            .foregroundStyle(Self.color(for: state))
    }

    static func symbol(for state: RunActivityAttributes.ContentState) -> String {
        if state.isFinished { return "checkmark.circle.fill" }
        if state.isOffRoute { return "exclamationmark.triangle.fill" }
        if state.detail != nil, let symbol = state.detailSymbol { return symbol }
        return "figure.run"
    }

    static func color(for state: RunActivityAttributes.ContentState) -> Color {
        state.isOffRoute && !state.isFinished ? .orange : .green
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
