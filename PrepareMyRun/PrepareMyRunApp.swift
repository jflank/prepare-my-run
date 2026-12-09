import SwiftUI
import SwiftData

@main
struct PrepareMyRunApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(for: [SavedLoop.self, BadStretch.self])
    }
}
