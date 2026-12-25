#if os(iOS)
import Foundation
import HealthKit

/// HealthKit is used to keep the app running during practice and to open the watch app. The iPhone side
/// never reads health data and never saves a workout.
enum WorkoutAccess {
    static let store = HKHealthStore()

    static var isAuthorized: Bool {
        HKHealthStore.isHealthDataAvailable()
            && store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized
    }

    /// The system shows its sheet only the first time.
    static func request() async {
        guard HKHealthStore.isHealthDataAvailable(),
              store.authorizationStatus(for: HKObjectType.workoutType()) == .notDetermined else { return }
        try? await store.requestAuthorization(toShare: [HKObjectType.workoutType()], read: [])
    }

    static var golfConfiguration: HKWorkoutConfiguration {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .golf
        configuration.locationType = .outdoor
        return configuration
    }
}

/// Keeps motion collection running with the iPhone locked in a pocket.
///
/// iOS 26 and later allow a primary `HKWorkoutSession` on iPhone, which grants background execution. On
/// earlier versions there is no equivalent for motion: collection continues while the app is legitimately
/// playing audio (metronome or feedback) and otherwise stops when iOS suspends the app. Silent audio is
/// never used as a workaround.
final class PhoneWorkoutKeeper: NSObject, HKWorkoutSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: HKWorkoutSession?

    static var isSupported: Bool {
        if #available(iOS 26.0, *) { HKHealthStore.isHealthDataAvailable() } else { false }
    }

    var isRunning: Bool { lock.withLock { session != nil } }

    func start() {
        guard #available(iOS 26.0, *), WorkoutAccess.isAuthorized, !isRunning,
              let new = try? HKWorkoutSession(healthStore: WorkoutAccess.store,
                                              configuration: WorkoutAccess.golfConfiguration) else { return }
        new.delegate = self
        lock.withLock { session = new }
        new.startActivity(with: Date())
    }

    func pause() { lock.withLock { session }?.pause() }
    func resume() { lock.withLock { session }?.resume() }

    /// Ends without a workout builder, so nothing is written to Health.
    func stop() {
        let old = lock.withLock { let old = session; session = nil; return old }
        old?.end()
    }

    private func clear(_ ended: HKWorkoutSession) {
        lock.withLock { if session === ended { session = nil } }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState, date: Date) {
        if toState == .ended || toState == .stopped { clear(workoutSession) }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        clear(workoutSession)
    }
}
#endif
