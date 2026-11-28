import SwiftUI
import MapKit
import CoreLocation

struct ContentView: View {
    static let targetMiles = 3.0
    static let loopColors: [Color] = [.blue, .orange, .purple, .green, .pink, .teal]

    // Start centered on the user's location; fall back to an automatic region
    // until a location fix arrives.
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)

    // Kept alive for the life of the view so the permission prompt can appear.
    @State private var locationManager = CLLocationManager()

    @State private var loops: [RunLoop] = []
    @State private var selectedID: RunLoop.ID?
    @State private var isSearching = false
    @State private var message: String?

    /// `nil` means start from the user's current location.
    @State private var customStart: StartPoint?
    @State private var showingStartPicker = false

    var body: some View {
        Map(position: $camera) {
            UserAnnotation()
            if let customStart {
                Marker("Start", systemImage: "flag.fill", coordinate: customStart.coordinate)
                    .tint(.green)
            }
            ForEach(Array(loops.enumerated()), id: \.element.id) { index, loop in
                MapPolyline(coordinates: loop.coordinates)
                    .stroke(
                        color(at: index).opacity(isDimmed(loop) ? 0.25 : 0.9),
                        style: StrokeStyle(
                            lineWidth: loop.id == selectedID ? 7 : 4,
                            lineCap: .round,
                            lineJoin: .round
                        )
                    )
            }
        }
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapScaleView()
        }
        .safeAreaInset(edge: .top) {
            startBar
        }
        .safeAreaInset(edge: .bottom) {
            controlPanel
        }
        .sheet(isPresented: $showingStartPicker) {
            StartPickerView(biasCoordinate: locationManager.location?.coordinate) { point in
                chooseStart(point)
            }
        }
        .onAppear {
            locationManager.requestWhenInUseAuthorization()
            #if DEBUG
            // Lets automated test runs pick a start and search without tapping:
            //   -startAddress "Prospect Park, Brooklyn" -autoFind
            Task {
                if let address = UserDefaults.standard.string(forKey: "startAddress"),
                   let point = try? await AddressSearch().resolve(address) {
                    chooseStart(point)
                }
                if ProcessInfo.processInfo.arguments.contains("-autoFind") {
                    await findLoops()
                }
            }
            #endif
        }
    }

    private var startBar: some View {
        HStack(spacing: 12) {
            Button {
                showingStartPicker = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: customStart == nil ? "location.fill" : "flag.fill")
                        .foregroundStyle(customStart == nil ? Color.blue : Color.green)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Start")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(customStart?.name ?? "Current Location")
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if customStart == nil {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if customStart != nil {
                Button {
                    chooseStart(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Use current location")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.thinMaterial, in: .rect(cornerRadius: 16))
        .padding(.horizontal)
        .disabled(isSearching)
    }

    /// Switch the start point (`nil` = current location) and clear old loops.
    private func chooseStart(_ point: StartPoint?) {
        customStart = point
        loops = []
        selectedID = nil
        message = nil
        if let point {
            camera = .region(MKCoordinateRegion(
                center: point.coordinate,
                latitudinalMeters: 3_000,
                longitudinalMeters: 3_000
            ))
        } else {
            camera = .userLocation(fallback: .automatic)
        }
    }

    private var controlPanel: some View {
        VStack(spacing: 12) {
            if !loops.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(loops.enumerated()), id: \.element.id) { index, loop in
                            loopChip(loop, color: color(at: index))
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }

            if let selected = loops.first(where: { $0.id == selectedID }) {
                Text("Gets \(selected.reachMiles, format: .number.precision(.fractionLength(1))) mi from start · \(selected.metrics.repeatedFraction, format: .percent.precision(.fractionLength(0))) retraced")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button {
                Task { await findLoops() }
            } label: {
                HStack(spacing: 8) {
                    if isSearching {
                        ProgressView()
                    }
                    Text(buttonTitle)
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isSearching)
        }
        .padding()
        .background(.thinMaterial, in: .rect(cornerRadius: 20))
        .padding()
    }

    private func loopChip(_ loop: RunLoop, color: Color) -> some View {
        let isSelected = loop.id == selectedID
        return Button {
            selectedID = isSelected ? nil : loop.id
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 10, height: 10)
                Text("\(loop.compassLabel) · \(loop.miles, format: .number.precision(.fractionLength(2))) mi")
                    .font(.subheadline.monospacedDigit())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isSelected ? color.opacity(0.25) : Color(.secondarySystemBackground), in: Capsule())
            .overlay(Capsule().stroke(isSelected ? color : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    private var buttonTitle: String {
        if isSearching {
            return loops.isEmpty ? "Finding loops…" : "Found \(loops.count), still looking…"
        }
        let miles = Self.targetMiles.formatted()
        return loops.isEmpty ? "Find \(miles)-mile loops" : "Find different loops"
    }

    private func color(at index: Int) -> Color {
        Self.loopColors[index % Self.loopColors.count]
    }

    private func isDimmed(_ loop: RunLoop) -> Bool {
        selectedID != nil && loop.id != selectedID
    }

    private func findLoops() async {
        isSearching = true
        loops = []
        selectedID = nil
        message = nil
        defer { isSearching = false }

        let start: CLLocationCoordinate2D?
        if let customStart {
            start = customStart.coordinate
        } else {
            start = await currentLocation()
        }
        guard let start else {
            message = "Couldn't get your location. Check that location access is allowed in Settings."
            return
        }

        let finder = LoopFinder(targetMiles: Self.targetMiles)
        finder.onWaiting = { waiting in
            message = waiting ? "Apple Maps asked us to slow down — waiting a moment…" : nil
        }
        do {
            try await finder.findLoops(from: start) { loop in
                loops.append(loop)
                camera = .automatic   // zoom to fit the loops found so far
            }
            if loops.isEmpty {
                message = "No loops close to \(Self.targetMiles.formatted()) miles found here. Try again, or start from a different spot."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func currentLocation() async -> CLLocationCoordinate2D? {
        if let cached = locationManager.location?.coordinate {
            return cached
        }
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if let location = update.location {
                    return location.coordinate
                }
                if update.authorizationDenied {
                    return nil
                }
            }
        } catch {}
        return nil
    }
}

#Preview {
    ContentView()
}
