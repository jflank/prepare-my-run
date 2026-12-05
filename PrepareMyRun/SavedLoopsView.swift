import SwiftUI
import SwiftData

/// Sheet listing saved loops. Tap one to load it; swipe to rename or delete.
struct SavedLoopsView: View {
    let onSelect: (SavedLoop) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SavedLoop.savedAt, order: .reverse) private var savedLoops: [SavedLoop]

    @State private var renaming: SavedLoop?
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(savedLoops) { saved in
                    Button {
                        onSelect(saved)
                        dismiss()
                    } label: {
                        row(saved)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            modelContext.delete(saved)
                            try? modelContext.save()
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            newName = saved.name
                            renaming = saved
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                }
            }
            .overlay {
                if savedLoops.isEmpty {
                    ContentUnavailableView(
                        "No saved loops",
                        systemImage: "bookmark",
                        description: Text("Select a loop on the map and tap the bookmark to save it.")
                    )
                }
            }
            .navigationTitle("Saved Loops")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Rename Loop", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField("Name", text: $newName)
                Button("Save") {
                    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let renaming, !trimmed.isEmpty {
                        renaming.name = trimmed
                        try? modelContext.save()
                    }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
        }
    }

    private func row(_ saved: SavedLoop) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(saved.name)
                .font(.headline)
            Text(details(saved))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let startName = saved.startName {
                HStack(spacing: 4) {
                    Image(systemName: "flag.fill")
                    Text(startName)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private func details(_ saved: SavedLoop) -> String {
        let miles = saved.miles.formatted(.number.precision(.fractionLength(2)))
        let reach = (saved.reach / LoopFinder.metersPerMile).formatted(.number.precision(.fractionLength(1)))
        let date = saved.savedAt.formatted(date: .abbreviated, time: .omitted)
        let climb = saved.elevationGain.map { " · ↑ \(ElevationService.feetLabel($0))" } ?? ""
        return "\(miles) mi\(climb) · reaches \(reach) mi · saved \(date)"
    }
}
