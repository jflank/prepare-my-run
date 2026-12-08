import SwiftUI

/// Small weather summary shown over the map: sky, temperature and humidity,
/// plus a warning line when the ground is wet or snowy. Tap for more.
struct WeatherBadge: View {
    let conditions: RunConditions
    @State private var expanded = false

    var body: some View {
        Button {
            withAnimation(.snappy) { expanded.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: conditions.symbolName)
                        .symbolRenderingMode(.multicolor)
                        .font(.title3)
                    Text("\(Int(conditions.temperatureF.rounded()))°F")
                        .font(.headline.monospacedDigit())
                    Text(conditions.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Label("\(Int(conditions.humidity.rounded()))%", systemImage: "humidity.fill")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Humidity \(Int(conditions.humidity.rounded())) percent")
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold())
                        .foregroundStyle(.tertiary)
                }

                if let note = conditions.groundNote {
                    Label(note, systemImage: conditions.ground == .snowy ? "snowflake" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.leading)
                }

                if expanded {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        row("Feels like", "\(Int(conditions.feelsLikeF.rounded()))°F")
                        row("Wind", "\(Int(conditions.windMph.rounded())) mph")
                        row("Chance of rain, next 3 h", "\(Int(conditions.rainChanceSoon.rounded()))%")
                        row("Rain, last 2 days", inches(conditions.rainLast48h))
                        row("Rain, last 3 days", inches(conditions.rainLast72h))
                    }
                    .font(.caption)
                    Text("Weather from Open-Meteo · updated \(conditions.fetchedAt, style: .time)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.thinMaterial, in: .rect(cornerRadius: 16))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }

    private func inches(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(2)))) in"
    }
}
