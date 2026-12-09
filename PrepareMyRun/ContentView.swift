import SwiftUI
import SwiftData
import MapKit
import CoreLocation

struct ContentView: View {
    static let loopColors: [Color] = [.blue, .orange, .purple, .green, .pink, .teal]

    /// Distances offered in the picker, in miles. 5K and 10K get their own labels.
    static let distanceOptions: [Double] = [1, 2, 3, 3.1, 4, 5, 6, 6.2, 8, 10]

    /// The loop distance to search for. Remembered between launches; in debug
    /// builds it can also be set with the launch argument `-targetMiles 5`.
    @AppStorage("targetMiles") private var targetMiles = 3.0
    /// Spoken cues during a run (mile splits, off-route). Read by `RunVoice`.
    @AppStorage(RunVoice.enabledKey) private var voiceCues = true
    @AppStorage(SettingsKey.removeDeadEnds) private var removeDeadEnds = false
    @AppStorage(SettingsKey.preferParks) private var preferParks = true
    @AppStorage(SettingsKey.useTrailData) private var useTrailData = false
    @AppStorage(SettingsKey.showElevation) private var showElevation = false
    @AppStorage(SettingsKey.logToHealth) private var logToHealth = true
    @AppStorage(SettingsKey.showWeather) private var showWeather = true
    @State private var showingSettings = false

    /// Weather at the start, when that setting is on.
    @State private var conditions: RunConditions?
    /// Where `conditions` was looked up, to know when it needs refreshing.
    @State private var conditionsLocation: CLLocation?
    @State private var isFetchingWeather = false

    /// Steep parts of loops are marked when the ground is wet or snowy.
    private var markSteepParts: Bool { conditions?.isSlippery ?? false }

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

    /// Set while a run is in progress.
    @State private var run: RunTracker?
    /// A way back to the start found mid-run, waiting for the runner to confirm.
    @State private var wayBack: WayBack?
    @State private var isFindingWayBack = false
    /// Loops run most of the way round this session but not saved yet, so a
    /// save right after the run counts it.
    @State private var completedUnsavedRuns: Set<RunLoop.ID> = []
    /// Set after the second run of a saved loop, to say directions are now off.
    @State private var directionsNoticeLoopID: RunLoop.ID?
    @State private var noticeVoice = RunVoice()

    @Environment(\.modelContext) private var modelContext
    @Query private var savedLoops: [SavedLoop]
    @Query private var badStretches: [BadStretch]
    /// A stretch of the selected loop tapped on the map, waiting to be marked.
    @State private var pendingStretch: [CLLocationCoordinate2D]?
    @State private var tappedMark: BadStretch?
    @State private var showingHistory = false
    /// Set while drawing a route by hand.
    @State private var drawing: RouteDrawing?
    /// The finger's path while tracing, in screen points.
    @State private var stroke: [CGPoint] = []
    @State private var showingSavedLoops = false
    /// Named trails near the start, for the trail out-and-back sheet.
    @State private var nearbyTrails: [NamedTrail]?
    /// Tracks near the start, for the track sheet.
    @State private var nearbyTracks: [RunningTrack]?
    /// A track picked for a lap run, before it starts.
    @State private var chosenTrack: RunningTrack?
    /// Set while a track run is in progress.
    @State private var lapRun: LapTracker?

    var body: some View {
        MapReader { proxy in
        Map(position: $camera) {
            BadStretchOverlay(stretches: badStretches)
            UserAnnotation()
            if let customStart {
                Marker("Start", systemImage: "flag.fill", coordinate: customStart.coordinate)
                    .tint(.green)
            }
            if let track = lapRun?.track ?? chosenTrack {
                Marker(track.name, systemImage: "circle.dashed", coordinate: track.coordinate)
                    .tint(.orange)
            }
            if let drawing {
                MapPolyline(coordinates: drawing.route)
                    .stroke(.purple, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                ForEach(Array(drawing.waypoints.enumerated()), id: \.offset) { i, waypoint in
                    Annotation("", coordinate: waypoint) {
                        Text("\(i + 1)")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(.purple, in: Circle())
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            .onTapGesture { drawing.waypoints.remove(at: i) }
                            .gesture(DragGesture(coordinateSpace: .global).onEnded { value in
                                if let c = proxy.convert(value.location, from: .global) { drawing.waypoints[i] = c }
                            })
                    }
                }
            }
            ForEach(Array(loops.enumerated()), id: \.element.id) { index, loop in
                if drawing == nil, run == nil || run?.loop.id == loop.id {
                    MapPolyline(coordinates: run?.routeCoordinates ?? loop.coordinates)
                        .stroke(
                            color(at: index).opacity(isDimmed(loop) ? 0.25 : 0.9),
                            style: StrokeStyle(
                                lineWidth: loop.id == selectedID ? 7 : 4,
                                lineCap: .round,
                                lineJoin: .round
                            )
                        )
                    if markSteepParts, let stretches = loop.steepStretches {
                        ForEach(stretches.indices, id: \.self) { i in
                            MapPolyline(coordinates: stretches[i])
                                .stroke(
                                    Color.red.opacity(isDimmed(loop) ? 0.3 : 1),
                                    style: StrokeStyle(
                                        lineWidth: loop.id == selectedID ? 7 : 4,
                                        lineCap: .round,
                                        lineJoin: .round
                                    )
                                )
                        }
                    }
                }
            }
            if let wayBack {
                MapPolyline(coordinates: wayBack.coordinates)
                    .stroke(.green, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round, dash: [8, 8]))
            }
        }
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapScaleView()
        }
        .overlay {
            if drawing?.mode == .freehand {
                // Tracing captures drags, so the map doesn't pan meanwhile.
                Color.clear
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { stroke.append($0.location) }
                        .onEnded { _ in
                            drawing?.setStroke(stroke.compactMap { proxy.convert($0, from: .local) })
                            stroke = []
                        })
                    .overlay {
                        Path { $0.addLines(stroke) }
                            .stroke(.purple.opacity(0.6), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                            .allowsHitTesting(false)
                    }
            }
        }
        .onTapGesture { point in
            guard let c = proxy.convert(point, from: .local) else { return }
            if let drawing {
                if drawing.mode == .waypoints { drawing.waypoints.append(c) }
                return
            }
            // Tap the selected loop to mark a stretch, or a mark to clear it.
            guard run == nil, lapRun == nil else { return }
            let route = loops.first { $0.id == selectedID }?.coordinates
            (pendingStretch, tappedMark) = StretchMarking.tap(at: c, route: route, marked: badStretches)
        }
        }
        .stretchMarkingDialogs(pending: $pendingStretch, tappedMark: $tappedMark)
        .onChange(of: badStretches.count) {
            for i in loops.indices { markStretches(&loops[i]) }
        }
        .sheet(isPresented: $showingHistory) {
            RunHistoryView()
        }
        .safeAreaInset(edge: .top) {
            if run == nil, lapRun == nil, drawing == nil {
                VStack(spacing: 8) {
                    startBar
                    if showWeather, let conditions {
                        WeatherBadge(conditions: conditions)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let drawing {
                DrawPanel(drawing: drawing) { loop in
                    self.drawing = nil
                    var loop = loop
                    markStretches(&loop)
                    loops = [loop]
                    selectedID = loop.id
                    lookUpElevation(for: loop)
                    lookUpTrails(for: loop)
                    camera = .automatic
                } onCancel: {
                    self.drawing = nil
                }
            } else if let lapRun {
                LapRunPanel(run: lapRun) { endLapRun() }
            } else if let run {
                runPanel(run)
            } else {
                controlPanel
            }
        }
        .alert("Turn directions off", isPresented: Binding(
            get: { directionsNoticeLoopID != nil },
            set: { if !$0 { directionsNoticeLoopID = nil } }
        )) {
            Button("OK", role: .cancel) {}
            Button("Keep directions") {
                if let saved = savedLoops.first(where: { $0.id == directionsNoticeLoopID }) {
                    saved.keepDirections = true
                    try? modelContext.save()
                }
            }
        } message: {
            Text(Self.directionsOffNotice)
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .onChange(of: showElevation) {
            // Turned on with loops already showing: look theirs up too.
            loops.forEach(lookUpElevation)
        }
        .onChange(of: markSteepParts) {
            // Just turned wet: find the steep parts of the loops showing.
            loops.forEach(lookUpElevation)
        }
        .onChange(of: showWeather) {
            conditions = nil
            conditionsLocation = nil
            Task { await refreshWeather() }
        }
        .sheet(isPresented: Binding(get: { nearbyTrails != nil }, set: { if !$0 { nearbyTrails = nil } })) {
            TrailPickerView(trails: nearbyTrails ?? []) { trail in
                Task { await runOutAndBack(on: trail) }
            }
        }
        .sheet(isPresented: Binding(get: { nearbyTracks != nil }, set: { if !$0 { nearbyTracks = nil } })) {
            TrackPickerView(tracks: nearbyTracks ?? [], targetMiles: targetMiles) { track in
                chosenTrack = track
                camera = .region(MKCoordinateRegion(center: track.coordinate, latitudinalMeters: 800, longitudinalMeters: 800))
            }
        }
        .sheet(isPresented: $showingSavedLoops) {
            SavedLoopsView { saved in
                open(saved)
            }
        }
        .sheet(isPresented: $showingStartPicker) {
            StartPickerView(biasCoordinate: locationManager.location?.coordinate) { point in
                chooseStart(point)
            }
        }
        .onAppear {
            locationManager.requestWhenInUseAuthorization()
            Task { await refreshWeather() }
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
                // -autoSave: save the first loop found. -openSaved: load the newest
                // saved loop. -showSaved: open the Saved Loops list.
                if ProcessInfo.processInfo.arguments.contains("-autoSave"), let first = loops.first {
                    toggleSaved(first)
                }
                if ProcessInfo.processInfo.arguments.contains("-openSaved") {
                    var newestFirst = FetchDescriptor<SavedLoop>(sortBy: [SortDescriptor(\.savedAt, order: .reverse)])
                    newestFirst.fetchLimit = 1
                    if let newest = try? modelContext.fetch(newestFirst).first {
                        open(newest)
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-showSaved") {
                    showingSavedLoops = true
                }
                // -showTracks / -showTrails / -showHistory: open those sheets.
                // -autoOutAndBack: run out and back on the nearest named trail.
                if ProcessInfo.processInfo.arguments.contains("-showTracks") {
                    await showNearbyTracks()
                    print("[tracks] \(nearbyTracks?.map { "\($0.name) \(Int($0.distance)) m" } ?? [])")
                }
                if ProcessInfo.processInfo.arguments.contains("-showTrails") || ProcessInfo.processInfo.arguments.contains("-autoOutAndBack") {
                    await showNearbyTrails()
                    print("[trails] named: \(nearbyTrails?.prefix(8).map { "\($0.name) \(Int($0.length)) m @\(Int($0.distanceFromStart))" } ?? [])")
                    if ProcessInfo.processInfo.arguments.contains("-autoOutAndBack"), let first = nearbyTrails?.first {
                        nearbyTrails = nil
                        await runOutAndBack(on: first)
                        print("[trails] out-and-back: \(loops.first.map { "\($0.shortLabel) \(Int($0.distance)) m, \(Int(($0.trailFraction ?? 0) * 100))% trail" } ?? "none") \(message ?? "")")
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-showHistory") {
                    showingHistory = true
                }
                // -drawDemo: draw a route through two waypoints near the start.
                if ProcessInfo.processInfo.arguments.contains("-drawDemo"), let start = await searchStart() {
                    let d = RouteDrawing(start: start)
                    drawing = d
                    d.waypoints = [LoopFinder.offset(start, bearing: 0, distance: 600),
                                   LoopFinder.offset(start, bearing: 80, distance: 700)]
                    while d.isRouting { try? await Task.sleep(for: .milliseconds(200)) }
                    print("[draw] \(Int(d.distance)) m, \(d.turns.count) turns: \(d.turns.prefix(4).map(\.instruction)) \(d.error ?? "")")
                }
                // -autoRun: start a run on the first loop found, and print its
                // points so a script can drive `simctl location start` along it.
                if ProcessInfo.processInfo.arguments.contains("-autoRun"), let first = loops.first {
                    selectedID = first.id
                    let points = first.coordinates.map { "\($0.latitude),\($0.longitude)" }
                    print("[run] points \(points.joined(separator: " "))")
                    startRun(on: first)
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

            Divider().frame(height: 28)

            Button {
                showingHistory = true
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.blue)
            .accessibilityLabel("Past runs")

            Button {
                showingSavedLoops = true
            } label: {
                Image(systemName: "bookmark")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.blue)
            .accessibilityLabel("Saved loops")

            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.blue)
            .accessibilityLabel("Settings")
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
            // Wide enough to show where loops of this distance will reach.
            let span = max(3_000, targetMiles * LoopFinder.metersPerMile * 0.8)
            camera = .region(MKCoordinateRegion(
                center: point.coordinate,
                latitudinalMeters: span,
                longitudinalMeters: span
            ))
        } else {
            camera = .userLocation(fallback: .automatic)
        }
        Task { await refreshWeather() }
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
                Text(details(selected))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let selected = loops.first(where: { $0.id == selectedID }), !isSearching {
                HStack(spacing: 12) {
                    let saved = isSaved(selected)
                    Button {
                        toggleSaved(selected)
                    } label: {
                        Image(systemName: saved ? "bookmark.fill" : "bookmark")
                            .font(.headline)
                            .frame(width: 28)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityLabel(saved ? "Remove from saved loops" : "Save loop")

                    Button {
                        startRun(on: selected)
                    } label: {
                        Label("Start run", systemImage: "figure.run")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.large)
                }
            }

            distancePicker

            if let chosenTrack {
                trackRow(chosenTrack)
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        guard let start = await searchStart() else { return }
                        drawing = RouteDrawing(start: start)
                    }
                } label: {
                    Label("Draw", systemImage: "scribble")
                        .frame(maxWidth: .infinity)
                }
                Button {
                    Task { await showNearbyTracks() }
                } label: {
                    Label("Track", systemImage: "circle.dashed")
                        .frame(maxWidth: .infinity)
                }
                if useTrailData {
                    Button {
                        Task { await showNearbyTrails() }
                    } label: {
                        Label("Out & back", systemImage: "figure.hiking")
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .disabled(isSearching)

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

    private var distancePicker: some View {
        HStack {
            Label("Distance", systemImage: "ruler")
                .foregroundStyle(.secondary)
            Spacer()
            Picker("Distance", selection: $targetMiles) {
                ForEach(Self.distanceOptions, id: \.self) { miles in
                    Text(Self.distanceLabel(miles)).tag(miles)
                }
                // Keep a value set from outside the list (e.g. a launch argument) selectable.
                if !Self.distanceOptions.contains(targetMiles) {
                    Text(Self.distanceLabel(targetMiles)).tag(targetMiles)
                }
            }
            .pickerStyle(.menu)
        }
        .font(.subheadline)
        .disabled(isSearching)
        .onChange(of: targetMiles) {
            // Loops found for the old distance no longer apply.
            loops = []
            selectedID = nil
            message = nil
        }
    }

    static func distanceLabel(_ miles: Double) -> String {
        switch miles {
        case 3.1: "5K · 3.1 mi"
        case 6.2: "10K · 6.2 mi"
        default: "\(miles.formatted()) mi"
        }
    }

    private func runPanel(_ run: RunTracker) -> some View {
        VStack(spacing: 12) {
            if run.isFinished {
                Text("Loop complete")
                    .font(.title2.bold())
            } else if run.isOffRoute, wayBack == nil {
                VStack(spacing: 6) {
                    Label("Off route · head back to the loop", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                    Button("Map a way back from here") {
                        Task { await findWayBack(for: run) }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .disabled(isFindingWayBack)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(.orange, in: .rect(cornerRadius: 12))
            }
            if let wayBack {
                wayBackCard(wayBack, run: run)
            }
            if run.givesDirections, !run.isFinished, !run.isOffRoute, let turn = run.nextTurn {
                HStack {
                    Label(turn.instruction, systemImage: "arrow.turn.up.right")
                        .font(.headline)
                        .lineLimit(2)
                    Spacer()
                    Text(Self.feetLabel(turn.distance))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }
            HStack {
                runStat("Done", meters: run.progress)
                Divider().frame(height: 44)
                runStat("Left", meters: run.remaining)
            }
            HStack(spacing: 12) {
                Button {
                    voiceCues.toggle()
                } label: {
                    Image(systemName: voiceCues ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.headline)
                        .frame(width: 28)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(voiceCues ? "Mute voice cues" : "Turn on voice cues")

                Button {
                    run.givesDirections.toggle()
                } label: {
                    Image(systemName: run.givesDirections ? "arrow.triangle.turn.up.right.diamond.fill" : "arrow.triangle.turn.up.right.diamond")
                        .font(.headline)
                        .frame(width: 28)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(run.givesDirections ? "Turn off turn directions" : "Turn on turn directions")

                if !run.isFinished {
                    Button {
                        Task { await findWayBack(for: run) }
                    } label: {
                        if isFindingWayBack {
                            ProgressView().frame(width: 28)
                        } else {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.headline)
                                .frame(width: 28)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(isFindingWayBack || wayBack != nil)
                    .accessibilityLabel("Head back")
                }

                Button(role: .destructive) {
                    endRun()
                } label: {
                    Text(run.isFinished ? "Finish" : "End run")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(run.isFinished ? .green : .red)
                .controlSize(.large)
            }
        }
        .padding()
        .background(.thinMaterial, in: .rect(cornerRadius: 20))
        .padding()
    }

    /// Shortest walking route from where the runner is to the start, shown
    /// for them to confirm before it replaces the rest of the loop.
    private func findWayBack(for run: RunTracker) async {
        guard let here = run.currentLocation?.coordinate ?? locationManager.location?.coordinate,
              let finish = run.routeCoordinates.last else {
            message = "Couldn't tell where you are yet."
            return
        }
        isFindingWayBack = true
        defer { isFindingWayBack = false }
        do {
            let route = try await WalkingDirections.route(from: here, to: finish)
            wayBack = WayBack(coordinates: route.polyline.coordinates, distance: route.distance, totalIfUsed: run.progress + route.distance)
        } catch {
            message = "Couldn't map a way back: \(error.localizedDescription)"
        }
    }

    private func wayBackCard(_ wayBack: WayBack, run: RunTracker) -> some View {
        VStack(spacing: 8) {
            Text("Way back: \(Self.milesLabel(wayBack.distance, digits: 2))")
                .font(.headline)
            Text("Run total \(Self.milesLabel(wayBack.totalIfUsed, digits: 2)) instead of \(Self.milesLabel(run.totalDistance, digits: 2))")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Button("Keep the loop") { self.wayBack = nil }
                    .buttonStyle(.bordered)
                Button("Use way back") {
                    run.replaceRest(with: wayBack.coordinates)
                    self.wayBack = nil
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.green.opacity(0.15), in: .rect(cornerRadius: 12))
    }

    static let directionsOffNotice = "You've run this loop twice. Turn directions are off for it from now on."

    /// "200 ft" for short distances, "0.3 mi" beyond about 0.1 mi.
    static func feetLabel(_ meters: CLLocationDistance) -> String {
        let feet = meters * 3.28084
        return feet < 1000 ? "\(Int((feet / 10).rounded() * 10)) ft" : milesLabel(meters)
    }

    private func runStat(_ title: String, meters: CLLocationDistance) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(meters / LoopFinder.metersPerMile, format: .number.precision(.fractionLength(2))) mi")
                .font(.title.bold().monospacedDigit())
        }
        .frame(maxWidth: .infinity)
    }

    private func isSaved(_ loop: RunLoop) -> Bool {
        savedLoops.contains { $0.id == loop.id }
    }

    private func toggleSaved(_ loop: RunLoop) {
        if let existing = savedLoops.first(where: { $0.id == loop.id }) {
            modelContext.delete(existing)
        } else {
            let saved = SavedLoop(loop: loop, startName: customStart?.name)
            if completedUnsavedRuns.contains(loop.id) { saved.runCount = 1 }
            modelContext.insert(saved)
        }
        try? modelContext.save()
        #if DEBUG
        print("[saved] \(isSaved(loop) ? "removed" : "saved") \(loop.compassLabel) loop")
        #endif
    }

    /// Show a saved loop on the map, selected and ready to run, starting from its own start.
    private func open(_ saved: SavedLoop) {
        let loop = saved.runLoop
        guard let start = loop.coordinates.first else { return }
        customStart = StartPoint(name: saved.startName ?? saved.name, coordinate: start)
        loops = [loop]
        markStretches(&loops[0])
        selectedID = loop.id
        lookUpElevation(for: loop)
        lookUpTrails(for: loop)
        message = nil
        camera = .automatic
    }

    private func startRun(on loop: RunLoop) {
        let saved = savedLoops.first { $0.id == loop.id }
        let tracker = RunTracker(loop: loop, givesDirections: saved?.givesDirections ?? true)
        tracker.start()
        run = tracker
        camera = .userLocation(followsHeading: true, fallback: .automatic)
        if logToHealth {
            // Asks only the first time; tracking carries on while the sheet is up.
            Task { await HealthLogger.requestAuthorization() }
        }
    }

    private func endRun() {
        guard let finished = run else { return }
        finished.stop()
        run = nil
        wayBack = nil
        countRun(finished)
        camera = .automatic
        if logToHealth {
            saveToHealth(start: finished.startedAt, route: finished.route)
        }
    }

    /// Counts a run that got most of the way round toward the loop's
    /// "learning" runs, after which turn directions stop.
    private func countRun(_ finished: RunTracker) {
        guard finished.totalDistance > 0, finished.progress >= 0.8 * finished.totalDistance else { return }
        let id = finished.loop.id
        guard let saved = savedLoops.first(where: { $0.id == id }) else {
            completedUnsavedRuns.insert(id)
            message = "Nice run! Tap the bookmark to save this loop. Turn directions stop after you've run it twice."
            return
        }
        saved.runCount += 1
        try? modelContext.save()
        if saved.runCount == RunTracker.learningRuns, !saved.keepDirections {
            directionsNoticeLoopID = id
            noticeVoice.say(Self.directionsOffNotice)
        }
    }

    private func details(_ loop: RunLoop) -> String {
        var parts = [
            "Gets \(loop.reachMiles.formatted(.number.precision(.fractionLength(1)))) mi from start",
            "\(loop.metrics.repeatedFraction.formatted(.percent.precision(.fractionLength(0)))) retraced",
        ]
        for kind in Set(loop.markedKinds).sorted(by: { $0.rawValue < $1.rawValue }) {
            parts.append("passes a stretch you marked \(kind.label.lowercased())")
        }
        if let park = loop.parkFraction {
            parts.append("\(park.formatted(.percent.precision(.fractionLength(0)))) in parks")
        }
        if let trail = loop.trailFraction {
            var text = "\(trail.formatted(.percent.precision(.fractionLength(0)))) on trails"
            if trail >= 0.05, let surface = loop.mainSurface { text += ", mostly \(surface)" }
            parts.append(text)
        }
        if showElevation, let gain = loop.elevationGain {
            parts.append("\(ElevationService.feetLabel(gain)) climb")
        }
        if markSteepParts, loop.steepStretches != nil {
            let dirt = loop.unpavedRanges == nil ? "" : " dirt"
            parts.append(loop.steepDistance > 0
                ? "\(Self.milesLabel(loop.steepDistance)) steep\(dirt) (red), slippery when wet"
                : "no steep\(dirt) parts")
            if loop.steepPavedDistance >= 50 {
                parts.append("\(Self.milesLabel(loop.steepPavedDistance)) steep pavement")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Looks up a loop's elevation (when elevation gain is shown, or steep
    /// parts need marking because it's wet) and fills in its climb and steep parts.
    private func lookUpElevation(for loop: RunLoop) {
        guard showElevation || markSteepParts, loop.steepStretches == nil else { return }
        Task {
            do {
                let profile = try await ElevationService.profile(along: loop.coordinates)
                var updated = loop
                updated.apply(profile)
                let gain = profile.gain
                // Apply to the loop as it is now, keeping anything filled in meanwhile.
                if let index = loops.firstIndex(where: { $0.id == loop.id }) {
                    loops[index].apply(profile)
                }
                // Keep it with the saved copy too, if there is one.
                if let saved = savedLoops.first(where: { $0.id == loop.id }), saved.elevationGain == nil {
                    saved.elevationGain = gain
                    try? modelContext.save()
                }
                #if DEBUG
                print("[elevation] \(loop.compassLabel) \(ElevationService.feetLabel(gain)) climb, \(Int(updated.steepDistance)) m steep in \(updated.steepStretches?.count ?? 0) stretches")
                #endif
            } catch {
                #if DEBUG
                print("[elevation] lookup failed: \(error.localizedDescription)")
                #endif
            }
        }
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
                Text("\(loop.shortLabel) · \(loop.miles, format: .number.precision(.fractionLength(2))) mi")
                    .lineLimit(1)
                    .font(.subheadline.monospacedDigit())
                if !loop.markedKinds.isEmpty {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .foregroundStyle(.brown)
                        .accessibilityLabel("Uses a stretch you marked")
                }
                if let trail = loop.trailFraction, trail >= 0.05 {
                    Label(trail.formatted(.percent.precision(.fractionLength(0))), systemImage: "figure.hiking")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.brown)
                        .accessibilityLabel("\(trail.formatted(.percent.precision(.fractionLength(0)))) on trails")
                } else if let park = loop.parkFraction, park >= 0.05 {
                    Label(park.formatted(.percent.precision(.fractionLength(0))), systemImage: "tree.fill")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.green)
                        .accessibilityLabel("\(park.formatted(.percent.precision(.fractionLength(0)))) in parks")
                }
                if showElevation, let gain = loop.elevationGain {
                    Text("↑ \(ElevationService.feetLabel(gain))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if markSteepParts, loop.steepDistance > 0 {
                    Label(Self.milesLabel(loop.steepDistance), systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.red)
                        .accessibilityLabel("\(Self.milesLabel(loop.steepDistance)) steep, slippery when wet")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isSelected ? color.opacity(0.25) : Color(.secondarySystemBackground), in: Capsule())
            .overlay(Capsule().stroke(isSelected ? color : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    /// "0.3 mi"
    static func milesLabel(_ meters: CLLocationDistance, digits: Int = 1) -> String {
        "\((meters / LoopFinder.metersPerMile).formatted(.number.precision(.fractionLength(digits)))) mi"
    }

    /// Looks up the weather at the start, unless it's off in Settings or
    /// was looked up nearby in the last 15 minutes.
    private func refreshWeather() async {
        guard showWeather else { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-pretendWet") {
            conditions = RunConditions(pretendWetAt: .now)
            return
        }
        #endif
        let coordinate: CLLocationCoordinate2D?
        if let customStart {
            coordinate = customStart.coordinate
        } else {
            coordinate = await currentLocation()
        }
        guard let coordinate, !isFetchingWeather else { return }
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        if let conditions, let conditionsLocation,
           conditionsLocation.distance(from: location) < 2_000,
           Date.now.timeIntervalSince(conditions.fetchedAt) < 15 * 60 {
            return
        }
        isFetchingWeather = true
        defer { isFetchingWeather = false }
        do {
            let fresh = try await WeatherService.conditions(at: coordinate)
            conditions = fresh
            conditionsLocation = location
            #if DEBUG
            print("[weather] \(fresh.summary) \(Int(fresh.temperatureF))°F \(Int(fresh.humidity))% rain 48h \(fresh.rainLast48h) in, ground \(fresh.ground)")
            #endif
        } catch {
            #if DEBUG
            print("[weather] lookup failed: \(error.localizedDescription)")
            #endif
        }
    }

    private var buttonTitle: String {
        if isSearching {
            return loops.isEmpty ? "Finding loops…" : "Found \(loops.count), still looking…"
        }
        let miles = targetMiles.formatted()
        return loops.isEmpty ? "Find \(miles)-mile loops" : "Find different loops"
    }

    private func color(at index: Int) -> Color {
        Self.loopColors[index % Self.loopColors.count]
    }

    private func isDimmed(_ loop: RunLoop) -> Bool {
        selectedID != nil && loop.id != selectedID
    }

    private func findLoops() async {
        Task { await refreshWeather() }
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

        let finder = LoopFinder(targetMiles: targetMiles, removeDeadEnds: removeDeadEnds)
        finder.closedStretches = badStretches.filter { $0.stretchKind == .closed }.map(\.coordinates)
        let target = targetMiles * LoopFinder.metersPerMile
        let aimRange = (target * 0.1)...(target * 0.4)
        var trailArea: TrailArea?
        if useTrailData {
            do {
                trailArea = try await TrailService.area(around: start, radius: target * 0.5)
                finder.aimBearings = TrailService.bearings(in: trailArea!, from: start, distance: aimRange, count: 2)
            } catch {
                message = "Couldn't get trail data from OpenStreetMap: \(error.localizedDescription)"
            }
        }
        if preferParks {
            let parks = await ParkFinder.parks(near: start, radius: target * 0.5)
            finder.parks = parks
            for b in ParkFinder.bearings(toward: parks, from: start, distance: aimRange, count: 3)
            where finder.aimBearings.count < 3 && finder.aimBearings.allSatisfy({ ParkFinder.angleBetween($0, b) >= 40 }) {
                finder.aimBearings.append(b)
            }
            #if DEBUG
            print("[parks] \(parks.count) nearby")
            #endif
        }
        #if DEBUG
        print("[loop] aiming at \(finder.aimBearings.map { Int($0) })")
        #endif
        finder.onWaiting = { waiting in
            message = waiting ? "Apple Maps asked us to slow down — waiting a moment…" : nil
        }
        do {
            try await finder.findLoops(from: start) { found in
                var loop = found
                if let trailArea { loop.apply(TrailService.info(for: loop.coordinates, in: trailArea)) }
                markStretches(&loop)
                loops.append(loop)
                lookUpElevation(for: loop)
                camera = .automatic   // zoom to fit the loops found so far
            }
            rankLoops()
            if loops.isEmpty {
                message = "No loops close to \(targetMiles.formatted()) miles found here. Try again, or start from a different spot."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func trackRow(_ track: RunningTrack) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(track.name).font(.headline).lineLimit(1)
                Text("\(LapTracker.spokenLaps(targetMiles * LoopFinder.metersPerMile / LapTracker.lapLength)) for \(targetMiles.formatted()) mi")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                chosenTrack = nil
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel track run")
            Button {
                startLapRun(on: track)
            } label: {
                Label("Start", systemImage: "figure.run").font(.headline)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
        }
    }

    private func showNearbyTracks() async {
        guard let start = await searchStart() else { return }
        isSearching = true
        defer { isSearching = false }
        nearbyTracks = await TrackFinder.tracks(near: start, radius: 8_000, useOpenStreetMap: useTrailData)
    }

    private func startLapRun(on track: RunningTrack) {
        let tracker = LapTracker(track: track, targetDistance: targetMiles * LoopFinder.metersPerMile)
        tracker.start()
        lapRun = tracker
        chosenTrack = nil
        camera = .userLocation(fallback: .automatic)
        if logToHealth {
            Task { await HealthLogger.requestAuthorization() }
        }
    }

    private func endLapRun() {
        guard let finished = lapRun else { return }
        finished.stop()
        lapRun = nil
        camera = .automatic
        if logToHealth {
            saveToHealth(start: finished.startedAt, route: finished.route)
        }
    }

    private func saveToHealth(start: Date, route: [CLLocation]) {
        Task {
            do {
                if try await HealthLogger.saveRun(start: start, end: .now, route: route) {
                    message = "Run saved to Apple Health."
                }
            } catch {
                message = "Couldn't save the run to Apple Health: \(error.localizedDescription)"
            }
        }
    }

    private func showNearbyTrails() async {
        guard let start = await searchStart() else { return }
        let target = targetMiles * LoopFinder.metersPerMile
        isSearching = true
        defer { isSearching = false }
        do {
            let area = try await TrailService.area(around: start, radius: target * 0.5)
            nearbyTrails = TrailOutAndBack.trails(in: area, near: start, maxDistance: target * 0.3)
        } catch {
            message = "Couldn't get trail data from OpenStreetMap: \(error.localizedDescription)"
        }
    }

    private func runOutAndBack(on trail: NamedTrail) async {
        guard let start = await searchStart() else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let target = targetMiles * LoopFinder.metersPerMile
            guard var loop = try await TrailOutAndBack.run(on: trail, from: start, targetDistance: target) else {
                message = "\(trail.name) is too far away or too short for a \(targetMiles.formatted())-mile out-and-back."
                return
            }
            if let area = try? await TrailService.area(around: start, radius: target * 0.5) {
                loop.apply(TrailService.info(for: loop.coordinates, in: area))
            }
            markStretches(&loop)
            loops = [loop]
            selectedID = loop.id
            lookUpElevation(for: loop)
            message = loop.distance < target * 0.9
                ? "The trail runs out, so this is \(Self.milesLabel(loop.distance)) instead of \(targetMiles.formatted()) mi."
                : nil
            camera = .automatic
        } catch {
            message = "Couldn't map a route to \(trail.name): \(error.localizedDescription)"
        }
    }

    /// Notes which marked stretches (muddy, too steep) a loop uses.
    private func markStretches(_ loop: inout RunLoop) {
        loop.markedKinds = StretchMarking.stretches(usedBy: loop.coordinates, from: badStretches).map(\.stretchKind)
    }

    /// The chosen start, or the current location.
    private func searchStart() async -> CLLocationCoordinate2D? {
        if let customStart { return customStart.coordinate }
        let here = await currentLocation()
        if here == nil { message = "Couldn't get your location. Check that location access is allowed in Settings." }
        return here
    }

    /// Once a search ends, list the best loops first: those running most
    /// through parks.
    private func rankLoops() {
        if markSteepParts, useTrailData {
            // Wet: least slippery dirt first.
            loops.sort { $0.steepDistance < $1.steepDistance }
        } else if preferParks || useTrailData {
            let score = { (loop: RunLoop) in max(loop.trailFraction ?? 0, loop.parkFraction ?? 0) }
            loops.sort { score($0) > score($1) }
        }
    }

    /// Looks up trail share and surfaces for a loop that doesn't have them
    /// (a saved loop being opened), when trail data is on.
    private func lookUpTrails(for loop: RunLoop) {
        guard useTrailData, loop.trailFraction == nil, let start = loop.coordinates.first else { return }
        Task {
            let reach = max(loop.metrics.reach + 200, 1_000)
            guard let area = try? await TrailService.area(around: start, radius: reach),
                  let index = loops.firstIndex(where: { $0.id == loop.id }) else { return }
            loops[index].apply(TrailService.info(for: loops[index].coordinates, in: area))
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

/// A route from mid-run back to the start, before the runner accepts it.
struct WayBack {
    let coordinates: [CLLocationCoordinate2D]
    let distance: CLLocationDistance
    /// Run length if it's used: miles done so far plus the way back.
    let totalIfUsed: CLLocationDistance
}
