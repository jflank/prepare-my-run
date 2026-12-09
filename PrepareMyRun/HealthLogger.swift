import Foundation
import CoreLocation
import HealthKit

/// Saves finished runs to Apple Health as outdoor running workouts, with
/// distance and the route the runner actually took.
enum HealthLogger {
    /// Runs shorter than this (in time or distance) aren't worth logging.
    static let minimumDuration: TimeInterval = 60
    static let minimumDistance: CLLocationDistance = 100

    private static let store = HKHealthStore()

    private static var typesToShare: Set<HKSampleType> {
        [
            HKObjectType.workoutType(),
            HKSeriesType.workoutRoute(),
            HKQuantityType(.distanceWalkingRunning),
        ]
    }

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    /// Shows the Health permission sheet if the user hasn't been asked yet.
    static func requestAuthorization() async {
        guard isAvailable else { return }
        try? await store.requestAuthorization(toShare: typesToShare, read: RunHistory.readTypes)
    }

    /// Saves a run. Returns false if it was too short, or Health isn't
    /// available or allowed.
    static func saveRun(start: Date, end: Date, route: [CLLocation]) async throws -> Bool {
        guard isAvailable,
              store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized
        else { return false }

        let distance = gpsDistance(route)
        guard end.timeIntervalSince(start) >= minimumDuration, distance >= minimumDistance else {
            return false
        }

        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .running
        configuration.locationType = .outdoor

        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        try await builder.beginCollection(at: start)
        let distanceSample = HKQuantitySample(
            type: HKQuantityType(.distanceWalkingRunning),
            quantity: HKQuantity(unit: .meter(), doubleValue: distance),
            start: start,
            end: end
        )
        try await builder.addSamples([distanceSample])
        try await builder.endCollection(at: end)
        guard let workout = try await builder.finishWorkout() else { return false }

        if route.count > 1 {
            let routeBuilder = HKWorkoutRouteBuilder(healthStore: store, device: .local())
            try await routeBuilder.insertRouteData(route)
            try await routeBuilder.finishRoute(with: workout, metadata: nil)
        }
        return true
    }

    /// Distance along the recorded fixes, skipping imprecise ones.
    static func gpsDistance(_ route: [CLLocation]) -> CLLocationDistance {
        let precise = route.filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 30 }
        return zip(precise, precise.dropFirst()).reduce(0) { $0 + $1.0.distance(from: $1.1) }
    }
}
