import SwiftUI
import MapKit
import HealthKit
import CoreLocation

/// Running workouts read back from Apple Health, from any app or the Watch.
enum RunHistory {
    private static let store = HKHealthStore()

    static var readTypes: Set<HKObjectType> {
        [HKObjectType.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.distanceWalkingRunning)]
    }

    static func requestAuthorization() async {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        try? await store.requestAuthorization(toShare: [], read: readTypes)
    }

    /// Running workouts from the last `days` days, newest first.
    static func recentRuns(days: Int = 90, limit: Int = 50) async throws -> [HKWorkout] {
        let since = Calendar.current.date(byAdding: .day, value: -days, to: .now)!
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(NSCompoundPredicate(andPredicateWithSubpredicates: [
                HKQuery.predicateForWorkouts(with: .running),
                HKQuery.predicateForSamples(withStart: since, end: nil),
            ]))],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: limit
        )
        return try await descriptor.result(for: store)
    }

    /// The GPS route recorded with a workout, if any.
    static func route(for workout: HKWorkout) async throws -> [CLLocation] {
        let routes = try await HKSampleQueryDescriptor(
            predicates: [.workoutRoute(HKQuery.predicateForObjects(from: workout))],
            sortDescriptors: []
        ).result(for: store)
        var locations: [CLLocation] = []
        for route in routes {
            locations += try await locationsOf(route)
        }
        return locations.sorted { $0.timestamp < $1.timestamp }
    }

    private static func locationsOf(_ route: HKWorkoutRoute) async throws -> [CLLocation] {
        try await withCheckedThrowingContinuation { continuation in
            var all: [CLLocation] = []
            let query = HKWorkoutRouteQuery(route: route) { _, batch, done, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                all += batch ?? []
                if done { continuation.resume(returning: all) }
            }
            store.execute(query)
        }
    }

    static func distance(of workout: HKWorkout) -> CLLocationDistance? {
        workout.statistics(for: HKQuantityType(.distanceWalkingRunning))?.sumQuantity()?.doubleValue(for: .meter())
    }
}

/// A run's route split into short pieces with their pace, for coloring.
struct RunReview {
    /// How fast a piece was, relative to the run's typical pace.
    enum Effort: CaseIterable {
        case fast, steady, slow, walking

        var color: Color {
            switch self {
            case .fast: .green
            case .steady: .blue
            case .slow: .orange
            case .walking: .red
            }
        }

        var label: String {
            switch self {
            case .fast: "Faster than usual"
            case .steady: "Steady"
            case .slow: "Slower"
            case .walking: "Walking or stopped"
            }
        }
    }

    struct Piece {
        let coordinates: [CLLocationCoordinate2D]
        let effort: Effort
        /// Distance from the start to the beginning of this piece, meters.
        let startAlong: CLLocationDistance
        let length: CLLocationDistance
    }

    /// Slower than this (about 16 min/mi) counts as walking.
    static let walkingSpeed: CLLocationSpeed = 1.7
    /// Route pieces about this long are given one pace.
    static let pieceLength: CLLocationDistance = 100

    let pieces: [Piece]
    let distance: CLLocationDistance
    let movingTime: TimeInterval
    let climb: CLLocationDistance
    /// Stretches walked (start along, length), merged.
    let walkedStretches: [(start: CLLocationDistance, length: CLLocationDistance)]

    init(route: [CLLocation]) {
        let fixes = route.filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 30 }
        var pieces: [Piece] = []
        var speeds: [(Double, Int)] = []
        var along: CLLocationDistance = 0
        var current: [CLLocation] = fixes.first.map { [$0] } ?? []
        var currentLength: CLLocationDistance = 0
        var moving: TimeInterval = 0
        var raw: [(coords: [CLLocationCoordinate2D], speed: Double, start: Double, length: Double)] = []
        for (a, b) in zip(fixes, fixes.dropFirst()) {
            let d = b.distance(from: a)
            let dt = b.timestamp.timeIntervalSince(a.timestamp)
            if dt > 0, d / dt >= 0.5 { moving += dt }
            currentLength += d
            current.append(b)
            if currentLength >= Self.pieceLength {
                let time = b.timestamp.timeIntervalSince(current[0].timestamp)
                raw.append((current.map(\.coordinate), time > 0 ? currentLength / time : 0, along, currentLength))
                along += currentLength
                current = [b]
                currentLength = 0
            }
        }
        if current.count > 1 {
            let time = current.last!.timestamp.timeIntervalSince(current[0].timestamp)
            raw.append((current.map(\.coordinate), time > 0 ? currentLength / time : 0, along, currentLength))
            along += currentLength
        }
        // "Usual" pace = median of the running pieces.
        let running = raw.map(\.speed).filter { $0 >= Self.walkingSpeed }.sorted()
        let median = running.isEmpty ? Self.walkingSpeed : running[running.count / 2]
        for piece in raw {
            let effort: Effort
            if piece.speed < Self.walkingSpeed { effort = .walking }
            else if piece.speed >= median * 1.07 { effort = .fast }
            else if piece.speed <= median * 0.88 { effort = .slow }
            else { effort = .steady }
            pieces.append(Piece(coordinates: piece.coords, effort: effort, startAlong: piece.start, length: piece.length))
            speeds.append((piece.speed, 0))
        }
        self.pieces = pieces
        distance = along
        movingTime = moving

        // Climb from GPS altitude, smoothed over ~10 fixes (GPS altitude is noisy).
        let altitudes = fixes.filter { $0.verticalAccuracy >= 0 && $0.verticalAccuracy <= 20 }.map(\.altitude)
        let window = 10
        var smoothed: [Double] = []
        if altitudes.count >= window {
            for i in 0...(altitudes.count - window) {
                smoothed.append(altitudes[i..<(i + window)].reduce(0, +) / Double(window))
            }
        }
        climb = zip(smoothed, smoothed.dropFirst()).reduce(0) { $0 + max($1.1 - $1.0, 0) }

        var walked: [(start: CLLocationDistance, length: CLLocationDistance)] = []
        for piece in pieces where piece.effort == .walking {
            if let last = walked.last, last.start + last.length >= piece.startAlong - 1 {
                walked[walked.count - 1].length += piece.length
            } else {
                walked.append((piece.startAlong, piece.length))
            }
        }
        walkedStretches = walked
    }
}

/// Sheet listing recent runs from Apple Health.
struct RunHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var runs: [HKWorkout]?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List(runs ?? [], id: \.uuid) { workout in
                NavigationLink {
                    RunDetailView(workout: workout)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(workout.startDate.formatted(date: .abbreviated, time: .shortened))
                            .font(.headline)
                        Text(summary(workout))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .overlay {
                if runs == nil, error == nil {
                    ProgressView()
                } else if let error {
                    ContentUnavailableView("Couldn't read runs", systemImage: "heart.slash", description: Text(error))
                } else if runs?.isEmpty == true {
                    ContentUnavailableView("No runs in the last 90 days", systemImage: "figure.run",
                                           description: Text("Runs from any app or Apple Watch show here. If you expected some, allow Prepare My Run to read workouts in the Health app: Profile → Apps → Prepare My Run."))
                }
            }
            .navigationTitle("Past Runs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                await RunHistory.requestAuthorization()
                do {
                    runs = try await RunHistory.recentRuns()
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private func summary(_ workout: HKWorkout) -> String {
        var parts: [String] = []
        if let d = RunHistory.distance(of: workout) {
            parts.append(ContentView.milesLabel(d, digits: 2))
            parts.append(RunDetailView.paceLabel(meters: d, seconds: workout.duration))
        }
        parts.append(Duration.seconds(workout.duration).formatted(.time(pattern: .hourMinuteSecond)))
        if let source = workout.sourceRevision.source.name as String? { parts.append(source) }
        return parts.joined(separator: " · ")
    }
}

/// One past run on a map, colored by pace, with walked stretches listed.
/// Tap the route to mark a stretch as muddy, too steep or closed.
struct RunDetailView: View {
    let workout: HKWorkout
    @State private var review: RunReview?
    @State private var route: [CLLocation] = []
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            if let review {
                MarkableMap(lines: review.pieces.map { ($0.coordinates, $0.effort.color) },
                            route: review.pieces.flatMap(\.coordinates))
                summary(review)
            } else if loading {
                ProgressView().frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView("No route", systemImage: "map",
                                       description: Text("This run was saved without a GPS route."))
            }
        }
        .navigationTitle(workout.startDate.formatted(date: .abbreviated, time: .omitted))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            defer { loading = false }
            guard let r = try? await RunHistory.route(for: workout), r.count > 1 else { return }
            route = r
            review = RunReview(route: r)
        }
    }

    private func summary(_ review: RunReview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                stat("Distance", ContentView.milesLabel(RunHistory.distance(of: workout) ?? review.distance, digits: 2))
                stat("Time", Duration.seconds(workout.duration).formatted(.time(pattern: .hourMinuteSecond)))
                stat("Pace", Self.paceLabel(meters: RunHistory.distance(of: workout) ?? review.distance, seconds: workout.duration))
                stat("Climb", ElevationService.feetLabel(review.climb))
            }
            HStack(spacing: 10) {
                ForEach(RunReview.Effort.allCases, id: \.self) { effort in
                    HStack(spacing: 4) {
                        Circle().fill(effort.color).frame(width: 8, height: 8)
                        Text(effort.label).font(.caption2)
                    }
                }
            }
            if !review.walkedStretches.isEmpty {
                Text("Walked or stopped: " + review.walkedStretches.prefix(5).map {
                    "\(ContentView.milesLabel($0.length, digits: 2)) at mile \(($0.start / LoopFinder.metersPerMile).formatted(.number.precision(.fractionLength(1))))"
                }.joined(separator: ", "))
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Text("Tap the route to mark a stretch as muddy, too steep or closed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(.thinMaterial)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold().monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "9:45 /mi"
    static func paceLabel(meters: CLLocationDistance, seconds: TimeInterval) -> String {
        guard meters > 0 else { return "–" }
        let perMile = seconds / (meters / LoopFinder.metersPerMile)
        return "\(Int(perMile) / 60):\(String(format: "%02d", Int(perMile) % 60)) /mi"
    }
}
