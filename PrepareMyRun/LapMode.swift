import SwiftUI
import MapKit
import CoreLocation
import Observation

/// A running track near the start.
struct RunningTrack: Identifiable, Equatable {
    var id: String { "\(name)|\(coordinate.latitude)|\(coordinate.longitude)" }
    let name: String
    let coordinate: CLLocationCoordinate2D
    /// Straight-line distance from the start, in meters.
    let distance: CLLocationDistance

    static func == (a: RunningTrack, b: RunningTrack) -> Bool { a.id == b.id }
}

enum TrackFinder {
    /// Running tracks within `radius` of `center`, nearest first. Uses Apple
    /// Maps search; with trail data on, also OpenStreetMap's `leisure=track`.
    @MainActor
    static func tracks(near center: CLLocationCoordinate2D, radius: CLLocationDistance, useOpenStreetMap: Bool) async -> [RunningTrack] {
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        var found: [(String, CLLocationCoordinate2D)] = []

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = "running track"
        request.region = MKCoordinateRegion(center: center, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
        if let response = try? await MKLocalSearch(request: request).start() {
            found += response.mapItems.map { ($0.name ?? "Track", $0.placemark.coordinate) }
        }
        if useOpenStreetMap {
            found += (try? await osmTracks(near: center, radius: radius)) ?? []
        }

        var tracks: [RunningTrack] = []
        for (name, c) in found {
            let d = origin.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
            guard d <= radius else { continue }
            // Apple Maps and OpenStreetMap often list the same track.
            let duplicate = tracks.contains {
                CLLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
                    .distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)) < 150
            }
            if !duplicate { tracks.append(RunningTrack(name: name, coordinate: c, distance: d)) }
        }
        tracks.sort { $0.distance < $1.distance }
        // OpenStreetMap tracks are often unnamed: name them after the school,
        // park or stadium they're in.
        for i in tracks.indices.prefix(8) where tracks[i].name == unnamed {
            if let place = await placeName(near: tracks[i].coordinate) {
                tracks[i] = RunningTrack(name: "\(place) track", coordinate: tracks[i].coordinate, distance: tracks[i].distance)
            }
        }
        return tracks
    }

    static let unnamed = "Running track"

    private static func placeName(near c: CLLocationCoordinate2D) async -> String? {
        let request = MKLocalPointsOfInterestRequest(center: c, radius: 250)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.school, .university, .stadium, .park, .fitnessCenter])
        let items = (try? await MKLocalSearch(request: request).start())?.mapItems ?? []
        let origin = CLLocation(latitude: c.latitude, longitude: c.longitude)
        return items.min {
            origin.distance(from: CLLocation(latitude: $0.placemark.coordinate.latitude, longitude: $0.placemark.coordinate.longitude))
                < origin.distance(from: CLLocation(latitude: $1.placemark.coordinate.latitude, longitude: $1.placemark.coordinate.longitude))
        }?.name
    }

    private struct OverpassResponse: Decodable {
        struct Element: Decodable {
            struct Center: Decodable { let lat: Double; let lon: Double }
            let tags: [String: String]?
            let center: Center?
        }
        let elements: [Element]
    }

    private static func osmTracks(near center: CLLocationCoordinate2D, radius: CLLocationDistance) async throws -> [(String, CLLocationCoordinate2D)] {
        let query = """
        [out:json][timeout:20];
        way["leisure"="track"]["sport"~"running|athletics"](around:\(Int(min(radius, 10_000))),\(center.latitude),\(center.longitude));
        out center tags;
        """
        let data = try await Overpass.query(query)
        return try JSONDecoder().decode(OverpassResponse.self, from: data).elements.compactMap { e in
            guard let c = e.center else { return nil }
            return (e.tags?["name"] ?? unnamed, CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon))
        }
    }
}

/// Counts laps on a 400 m track. GPS is poor at tight laps, so laps are
/// counted from distance run (GPS distance, smoothed) and the runner can
/// tap to add or take away a lap. A correction also recalibrates the count
/// from then on, since GPS tends to be off by the same factor every lap.
@Observable
@MainActor
final class LapTracker {
    static let lapLength: CLLocationDistance = 400
    /// Fixes less accurate than this are skipped.
    static let maximumAccuracy: CLLocationAccuracy = 20
    /// Moves shorter than this between fixes are GPS jitter while standing.
    static let minimumMove: CLLocationDistance = 2
    /// Faster than this between fixes is a GPS jump, not running.
    static let maximumSpeed: CLLocationSpeed = 8

    let track: RunningTrack
    let targetDistance: CLLocationDistance
    private(set) var startedAt = Date()
    private(set) var route: [CLLocation] = []
    /// GPS distance since the start, in meters.
    private(set) var gpsDistance: CLLocationDistance = 0
    /// Laps added or taken away by the runner.
    private(set) var correction = 0
    /// GPS meters per real meter, learned from corrections.
    private var gpsScale = 1.0
    /// Laps counted (from GPS) at the last correction, and the GPS distance then.
    private var anchorLaps = 0.0
    private var anchorGPS: CLLocationDistance = 0

    private var updates: Task<Void, Never>?
    private var backgroundSession: CLBackgroundActivitySession?
    private let liveActivity = RunLiveActivity()
    private let voice = RunVoice()
    private var announcedLaps = 0
    private var announcedMiles = 0
    private var announcedFinish = false
    private var lastGood: CLLocation?

    init(track: RunningTrack, targetDistance: CLLocationDistance) {
        self.track = track
        self.targetDistance = targetDistance
    }

    var targetLaps: Double { targetDistance / Self.lapLength }
    /// Laps done, with fractions.
    var laps: Double { max(anchorLaps + (gpsDistance - anchorGPS) / gpsScale / Self.lapLength, 0) }
    var distanceDone: CLLocationDistance { laps * Self.lapLength }
    var remaining: CLLocationDistance { max(targetDistance - distanceDone, 0) }
    var isFinished: Bool { remaining <= 10 }

    func start() {
        startedAt = Date()
        backgroundSession = CLBackgroundActivitySession()
        liveActivity.start(totalMiles: targetDistance / LoopFinder.metersPerMile, directionLabel: "Track")
        voice.say("Track run. \(Self.spokenLaps(targetLaps)) to go.")
        updates = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.fitness) {
                    guard let self, !Task.isCancelled else { return }
                    if let location = update.location { self.record(location) }
                }
            } catch {}
        }
    }

    func stop() {
        updates?.cancel()
        updates = nil
        backgroundSession?.invalidate()
        backgroundSession = nil
        liveActivity.end()
        voice.stop()
    }

    func record(_ location: CLLocation) {
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= Self.maximumAccuracy else { return }
        route.append(location)
        defer { update() }
        guard let last = lastGood else { lastGood = location; return }
        let d = location.distance(from: last)
        let dt = location.timestamp.timeIntervalSince(last.timestamp)
        guard d >= Self.minimumMove else { return }
        lastGood = location
        guard dt <= 0 || d / dt <= Self.maximumSpeed else { return }
        gpsDistance += d
    }

    /// The runner says the count is off by `delta` laps (+1 or −1). The
    /// GPS scale is relearned from how many laps that makes.
    func correct(by delta: Int) {
        let corrected = max(laps + Double(delta), 0)
        let realDistance = corrected * Self.lapLength
        if corrected >= 2, gpsDistance > 0 {
            gpsScale = min(max(gpsDistance / realDistance, 0.6), 1.6)
        }
        anchorLaps = corrected
        anchorGPS = gpsDistance
        correction += delta
        announcedLaps = Int(corrected)
        voice.say("Lap \(Int(corrected) + 1).")
        update()
    }

    private func update() {
        let wholeLaps = Int(laps)
        if isFinished {
            if !announcedFinish {
                announcedFinish = true
                voice.say("Done! \(Self.spokenLaps(laps)), \(RunTracker.spokenMiles(distanceDone / LoopFinder.metersPerMile)). Nice run!")
            }
        } else if wholeLaps > announcedLaps {
            announcedLaps = wholeLaps
            var text = "Lap \(wholeLaps). \(Self.spokenLaps(max(targetLaps - Double(wholeLaps), 0))) to go."
            let miles = Int(distanceDone / LoopFinder.metersPerMile)
            if miles > announcedMiles {
                announcedMiles = miles
                text += " \(RunTracker.spokenMiles(Double(miles))) done."
            }
            voice.say(text)
        }
        liveActivity.update(doneMiles: distanceDone / LoopFinder.metersPerMile, leftMiles: remaining / LoopFinder.metersPerMile,
                            isFinished: isFinished, isOffRoute: false,
                            detail: lapText, detailSymbol: "circle.dashed")
    }

    var lapText: String {
        "Lap \(min(Int(laps) + 1, Int(targetLaps.rounded(.up)))) of \(targetLaps.formatted(.number.precision(.fractionLength(0...1))))"
    }

    /// "12 and a half laps", "1 lap"
    static func spokenLaps(_ laps: Double) -> String {
        let halves = (laps * 2).rounded()
        let whole = Int(halves / 2)
        let half = Int(halves) % 2 == 1
        if whole == 0 && half { return "half a lap" }
        let base = "\(whole)\(half ? " and a half" : "")"
        return base + (whole == 1 && !half ? " lap" : " laps")
    }
}

/// Sheet listing nearby tracks.
struct TrackPickerView: View {
    let tracks: [RunningTrack]
    let targetMiles: Double
    let onPick: (RunningTrack) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(tracks) { track in
                Button {
                    onPick(track)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.name).font(.headline)
                        Text("\(ContentView.milesLabel(track.distance)) away")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .overlay {
                if tracks.isEmpty {
                    ContentUnavailableView("No tracks found nearby", systemImage: "circle.dashed")
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("\(targetMiles.formatted()) mi is \(LapTracker.spokenLaps(targetMiles * LoopFinder.metersPerMile / LapTracker.lapLength)) of a 400 m track.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding()
            }
            .navigationTitle("Run on a Track")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

/// The panel shown during a track run.
struct LapRunPanel: View {
    let run: LapTracker
    let onEnd: () -> Void
    @AppStorage(RunVoice.enabledKey) private var voiceCues = true

    var body: some View {
        VStack(spacing: 12) {
            Text(run.isFinished ? "Done" : run.lapText)
                .font(.title2.bold())
            Text(run.track.name)
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                stat("Done", run.distanceDone)
                Divider().frame(height: 44)
                stat("Left", run.remaining)
            }
            HStack(spacing: 12) {
                Button { run.correct(by: -1) } label: { Text("−1 lap").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                Button { run.correct(by: 1) } label: { Text("+1 lap").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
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
                Button(role: .destructive, action: onEnd) {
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

    private func stat(_ title: String, _ meters: CLLocationDistance) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text("\(meters / LoopFinder.metersPerMile, format: .number.precision(.fractionLength(2))) mi")
                .font(.title.bold().monospacedDigit())
        }
        .frame(maxWidth: .infinity)
    }
}
