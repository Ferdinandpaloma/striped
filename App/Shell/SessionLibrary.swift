import Foundation
import Observation
import SwingCore
import SwingSession

/// In-memory copy of stored sessions, refreshed whenever the controller reports a change.
@MainActor @Observable
final class SessionLibrary {
    private(set) var sessions: [SessionRecord] = []
    private(set) var isLoaded = false
    private(set) var loadError: String?

    func reload(from store: any SessionStoring) async {
        if isLoaded {
            // Coalesce bursts, such as several swings analysed together.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
        }
        do {
            let loaded = try await store.sessions()
            guard !Task.isCancelled else { return }
            sessions = loaded
            loadError = nil
        } catch { loadError = error.localizedDescription }
        isLoaded = true
    }

    /// Simulated sessions never mix with real ones unless simulated mode is on.
    func included(_ settings: UserSettings) -> [SessionRecord] {
        sessions.filter { $0.isSimulated == false || settings.useSimulatedSensors }
    }
}

extension PracticeController {
    /// The live copy wins over the stored one.
    func record(_ id: UUID, in library: SessionLibrary) -> SessionRecord? {
        session?.id == id ? session : library.sessions.first { $0.id == id }
    }
    func swing(_ link: SwingLink, in library: SessionLibrary) -> SwingRecord? {
        record(link.sessionID, in: library)?.swings.first { $0.id == link.swingID }
    }
}
