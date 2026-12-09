import SwiftUI

/// UserDefaults keys for the app's settings.
enum SettingsKey {
    static let removeDeadEnds = "removeDeadEnds"
    static let showElevation = "showElevation"
    static let logToHealth = "logToHealth"
    static let showWeather = "showWeather"
    static let preferParks = "preferParks"
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage(SettingsKey.removeDeadEnds) private var removeDeadEnds = false
    @AppStorage(SettingsKey.preferParks) private var preferParks = true
    @AppStorage(SettingsKey.showElevation) private var showElevation = false
    @AppStorage(RunVoice.enabledKey) private var voiceCues = true
    @AppStorage(SettingsKey.logToHealth) private var logToHealth = true
    @AppStorage(SettingsKey.showWeather) private var showWeather = true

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
                    Toggle("Prefer parks", isOn: $preferParks)
                } footer: {
                    Text("Aim some loops at nearby parks, nature reserves and hiking spots, and list loops that run through parks first. Uses Apple Maps only.")
                }

                Section {
                    Toggle("Show elevation gain", isOn: $showElevation)
                } footer: {
                    Text("Looks up how much each loop climbs, using the free Open-Meteo service (open-meteo.com). This sends points along each loop, which are near where you start, off your phone. Nothing else about you is sent.")
                }

                Section {
                    Toggle("Weather and trail conditions", isOn: $showWeather)
                } footer: {
                    Text("Show the weather at the start, and how much rain fell in the last few days. When it's wet or snowy, steep parts of each loop (10% grade or more, up or down) are marked red, since that's where mud and ice make you slip. Uses Open-Meteo: your start, rounded to about 1 km, is sent for the weather, and points along each loop for the steepness.")
                }

                Section {
                    Toggle("Voice cues", isOn: $voiceCues)
                } header: {
                    Text("During a run")
                } footer: {
                    Text("Announce each mile, and say when you're off route. The phone still buzzes when you're off route if this is off.")
                }

                if HealthLogger.isAvailable {
                    Section {
                        Toggle("Log runs to Apple Health", isOn: $logToHealth)
                    } footer: {
                        Text("Save each run as an outdoor running workout with its distance and route. To change what the app may write, go to the Health app: Profile → Apps → Prepare My Run.")
                    }
                }
            }
            .onChange(of: logToHealth) {
                if logToHealth {
                    Task { await HealthLogger.requestAuthorization() }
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
