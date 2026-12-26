import Foundation
import Observation
import OSLog
import SwingAnalytics
import SwingCore
import SwingSession
import WidgetKit

/// Keeps the widgets' snapshot current and reloads them only when what they show has changed.
@MainActor
final class WidgetSnapshotWriter {
    private static let logger = Logger(subsystem: "com.ferdinandpaloma.swingwright", category: "Widgets")
    private weak var controller: PracticeController?
    private let coach = CoachingEngine()
    private var last = WidgetSnapshot.load()
    private var pending: Task<Void, Never>?

    init(controller: PracticeController) {
        self.controller = controller
        track()
    }

    private func track() {
        guard let controller else { return }
        let isReady = withObservationTracking {
            _ = controller.settings
            // Revision 0 means stored data has not been loaded. A running session is written once it ends.
            return controller.storeRevision > 0 && !controller.isActive
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        pending?.cancel()
        guard isReady else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1)) // several changes usually come together
            guard !Task.isCancelled else { return }
            await self?.update()
        }
    }

    private func update() async {
        guard let controller, let stored = try? await controller.store.sessions(), !Task.isCancelled else { return }
        let real = stored.filter { !$0.isSimulated }
        // Progress is worked out here because the controller's figure can belong to simulated sessions.
        let snapshot = WidgetSnapshot(
            session: real.first { $0.endDate != nil && !$0.swings.isEmpty }.map(Self.summary),
            goal: controller.settings.goal.map { WidgetSnapshot.Goal(coach.progress(for: $0, sessions: real, settings: controller.settings)) })
        guard snapshot != last else { return }
        do {
            guard try snapshot.save() else {
                Self.logger.notice("No App Group container, widgets stay empty")
                return
            }
            last = snapshot
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.widgetKind)
        } catch { Self.logger.error("Widget snapshot failed: \(error.localizedDescription, privacy: .public)") }
    }

    private static func summary(_ session: SessionRecord) -> WidgetSnapshot.Session {
        let counted = session.countedSwings
        let tempo = counted.filter { $0.club == session.club }.statistics(.tempoRatio)
        return WidgetSnapshot.Session(date: session.startDate, clubName: session.club.displayName, swingCount: counted.count,
                                      tempoRatio: tempo?.mean, path: counted.last { $0.path != nil }?.path)
    }
}
