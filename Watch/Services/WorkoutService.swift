import Foundation
import HealthKit

/// Runs the golf workout that keeps the app, and therefore motion recording, alive with the wrist down.
@MainActor
final class WorkoutService: NSObject {
    /// The system or another app ended the workout.
    var onLost: (() -> Void)?
    /// Side button + Digital Crown.
    var onPauseToggleRequest: (() -> Void)?

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var request: Task<Void, Never>?

    var isActive: Bool { session != nil }
    /// The golfer has not answered the permission request yet.
    var needsPermission: Bool {
        HKHealthStore.isHealthDataAvailable() && store.authorizationStatus(for: .workoutType()) == .notDetermined
    }
    var isDenied: Bool { store.authorizationStatus(for: .workoutType()) == .sharingDenied }

    static var configuration: HKWorkoutConfiguration {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .golf
        configuration.locationType = .outdoor
        return configuration
    }

    /// Returns when the golfer has answered; the system shows nothing on later calls.
    func requestPermission() async {
        guard needsPermission else { return }
        let running = request ?? Task { try? await store.requestAuthorization(toShare: [.workoutType()], read: []) }
        request = running
        await running.value
        request = nil
    }

    /// Returns false when recording has to do without a workout.
    func start(at date: Date) async -> Bool {
        if isActive { return true }
        guard HKHealthStore.isHealthDataAvailable(),
              store.authorizationStatus(for: .workoutType()) == .sharingAuthorized,
              let session = try? HKWorkoutSession(healthStore: store, configuration: Self.configuration) else { return false }
        let builder = session.associatedWorkoutBuilder()
        session.delegate = self
        self.session = session
        self.builder = builder
        session.startActivity(with: date)
        do {
            try await builder.beginCollection(at: date)
        } catch {
            // The session still keeps the app running; only saving is affected.
            self.builder = nil
        }
        return self.session != nil
    }

    func pause() { session?.pause() }
    func resume() { session?.resume() }

    func end(save: Bool) async {
        guard let session else { return }
        let builder = builder
        self.session = nil
        self.builder = nil
        session.delegate = nil
        let date = Date()
        session.stopActivity(with: date)
        if let builder {
            do {
                try await builder.endCollection(at: date)
                if save { _ = try await builder.finishWorkout() } else { builder.discardWorkout() }
            } catch {
                builder.discardWorkout()
            }
        }
        session.end()
    }

    /// Reattaches to a workout that kept running after this app was terminated.
    func recover() async -> Bool {
        guard let session = try? await store.recoverActiveWorkoutSession() else { return false }
        session.delegate = self
        self.session = session
        builder = session.associatedWorkoutBuilder()
        return true
    }
}

extension WorkoutService: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        guard toState == .ended || toState == .stopped else { return }
        lost(workoutSession)
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        lost(workoutSession)
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didGenerate event: HKWorkoutEvent) {
        guard event.type == .pauseOrResumeRequest else { return }
        Task { @MainActor in onPauseToggleRequest?() }
    }

    private nonisolated func lost(_ workoutSession: HKWorkoutSession) {
        let id = ObjectIdentifier(workoutSession)
        Task { @MainActor in
            guard let session, ObjectIdentifier(session) == id else { return }
            self.session = nil
            builder = nil
            onLost?()
        }
    }
}
