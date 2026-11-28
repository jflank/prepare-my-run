import SwiftUI
import MapKit

/// Sheet for choosing where the run starts: current location or a searched address.
struct StartPickerView: View {
    /// Used to rank nearby suggestions first.
    let biasCoordinate: CLLocationCoordinate2D?
    /// Called with the chosen start, or `nil` for "Current Location".
    let onPick: (StartPoint?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = AddressSearch()
    @State private var isSearchActive = true
    @State private var isResolving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onPick(nil)
                        dismiss()
                    } label: {
                        Label("Current Location", systemImage: "location.fill")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    ForEach(search.suggestions) { suggestion in
                        Button {
                            Task { await pick(suggestion.query, name: suggestion.title) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggestion.title)
                                    .foregroundStyle(.primary)
                                if !suggestion.subtitle.isEmpty {
                                    Text(suggestion.subtitle)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Start From")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $search.query,
                isPresented: $isSearchActive,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Address or place"
            )
            .onSubmit(of: .search) {
                Task { await pick(search.query, name: nil) }
            }
            .onChange(of: search.query) {
                errorMessage = nil
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .overlay {
                if isResolving {
                    ProgressView()
                }
            }
            .disabled(isResolving)
            .onAppear {
                if let biasCoordinate {
                    search.bias(toward: biasCoordinate)
                }
            }
        }
    }

    private func pick(_ query: String, name: String?) async {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isResolving = true
        defer { isResolving = false }
        do {
            var point = try await search.resolve(query)
            if let name { point.name = name }
            onPick(point)
            dismiss()
        } catch {
            errorMessage = "Couldn't find “\(query)”. Try a fuller address."
        }
    }
}
