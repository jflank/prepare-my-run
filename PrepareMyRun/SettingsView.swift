import SwiftUI

/// UserDefaults keys for the app's settings.
enum SettingsKey {
    static let removeDeadEnds = "removeDeadEnds"
    static let showElevation = "showElevation"
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage(SettingsKey.removeDeadEnds) private var removeDeadEnds = false
    @AppStorage(SettingsKey.showElevation) private var showElevation = false
    @AppStorage(RunVoice.enabledKey) private var voiceCues = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Remove dead ends", isOn: $removeDeadEnds)
                } header: {
                    Text("Finding loops")
                } footer: {
                    Text("Cut out short stretches where a loop runs up a street and turns straight back. Leave off if you like running to the end of a street and back. Applies to the next search.")
                }

                Section {
                    Toggle("Show elevation gain", isOn: $showElevation)
                } footer: {
                    Text("Looks up how much each loop climbs, using the free Open-Meteo service (open-meteo.com). This sends points along each loop, which are near where you start, off your phone. Nothing else about you is sent.")
                }

                Section {
                    Toggle("Voice cues", isOn: $voiceCues)
                } header: {
                    Text("During a run")
                } footer: {
                    Text("Announce each mile, and say when you're off route. The phone still buzzes when you're off route if this is off.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

#Preview {
    SettingsView()
}
