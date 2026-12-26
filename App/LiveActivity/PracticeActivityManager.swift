import ActivityKit
import Foundation
import Observation
import OSLog
import SwingCore
import SwingSession

/// Mirrors the practice session into a Live Activity. Observes the controller directly rather than through
/// SwiftUI so updates continue while the app is in the background.
@MainActor
final class PracticeActivityManager {
    private struct Snapshot: Equatable {
        var isActive: Bool
        var isPaused: Bool
        var club: Club?
        var swingCount: Int
        var tempo: Double?
        var isOnTarget: Bool?
        var isSimulated: Bool
        var path: PathSketch?
        var goal: GoalProgress?
    }

    private static let logger = Logger(subsystem: "com.ferdinandpaloma.swingwright", category: "LiveActivity")
    private weak var controller: PracticeController?
    /// `Activity` is not Sendable, so ordered work looks it up by identifier.
    private var activityID: String?
    private var last: Snapshot?
    /// Keeps updates in order.
    private var pending: Task<Void, Never>?

    init(controller: PracticeController) {
        self.controller = controller
        // A crash can leave an activity behind.
        for id in Activity<PracticeActivityAttributes>.activities.map(\.id) {
            enqueue { await Self.find(id)?.end(nil, dismissalPolicy: .immediate) }
        }
        track()
    }

    private func track() {
        guard let controller else { return }
        let snapshot = withObservationTracking { Self.snapshot(controller) } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        guard snapshot != last else { return }
        last = snapshot
        apply(snapshot, elapsed: controller.elapsed())
    }

    private static func snapshot(_ controller: PracticeController) -> Snapshot {
        let swing = controller.latestSwing
        let tempo = swing?.value(.tempoRatio)
        return Snapshot(
            isActive: controller.state == .recording || controller.state == .paused,
            isPaused: controller.state == .paused, club: controller.session?.club,
            swingCount: controller.swings.count, tempo: tempo,
            isOnTarget: swing.flatMap { s in tempo.map { controller.settings.targets(for: s.club).contains(tempo: $0) } },
            isSimulated: controller.session?.isSimulated ?? false,
            path: swing?.path, goal: controller.goalProgress)
    }

    private func apply(_ snapshot: Snapshot, elapsed: TimeInterval) {
        guard snapshot.isActive else { return end() }
        let state = PracticeActivityAttributes.ContentState(
            clubName: snapshot.club?.displayName ?? "Practice", swingCount: snapshot.swingCount,
            tempoRatio: snapshot.tempo, isOnTarget: snapshot.isOnTarget, isPaused: snapshot.isPaused,
            timerStart: Date().addingTimeInterval(-elapsed), elapsed: elapsed, path: snapshot.path,
            goalSet: snapshot.goal?.currentSet, goalRequiredHits: snapshot.goal?.requiredHits, goalTitle: snapshot.goal?.goal.kind.title)
        // Longer than the controller's 15-minute auto-stop.
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(20 * 60))
        if let id = activityID {
            enqueue { await Self.find(id)?.update(content) }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            // Requests fail in the background (for example a start from the watch); the next change retries.
            do {
                activityID = try Activity.request(attributes: PracticeActivityAttributes(isSimulated: snapshot.isSimulated), content: content).id
            } catch { Self.logger.error("Live Activity request failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    private func end() {
        guard let id = activityID else { return }
        activityID = nil
        enqueue { await Self.find(id)?.end(nil, dismissalPolicy: .immediate) }
    }

    private nonisolated static func find(_ id: String) -> Activity<PracticeActivityAttributes>? {
        Activity<PracticeActivityAttributes>.activities.first { $0.id == id }
    }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        let previous = pending
        pending = Task {
            await previous?.value
            await work()
        }
    }
}
