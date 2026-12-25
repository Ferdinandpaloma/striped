import Observation
import SwiftUI
import SwingCore

enum AppTab: String, Hashable { case home, practice, history, settings }

/// App-wide navigation state.
@MainActor @Observable
final class Router {
    var tab: AppTab = LaunchOptions.startTab ?? .home
    /// Presents the summary after a session ends, however it was stopped.
    var finishedSession: SessionLink?
    /// Sheets that present errors themselves; the root stays quiet while any is open.
    var openSheets = 0
    var club: Club {
        didSet { UserDefaults.standard.set(club.rawValue, forKey: "practiceClub") }
    }

    init() { club = UserDefaults.standard.string(forKey: "practiceClub").flatMap(Club.init) ?? .iron }
}

/// Navigation values. Records are looked up when shown so edits are always current.
struct SessionLink: Hashable, Identifiable { let id: UUID }
struct SwingLink: Hashable { let sessionID: UUID; let swingID: UUID }
struct CompareLink: Hashable { let first: SwingLink; let second: SwingLink }
struct CameraLink: Hashable {}
struct DeviceLink: Hashable { let source: SensorSource }

extension SwingRecord {
    var link: SwingLink { SwingLink(sessionID: sessionID, swingID: id) }
}

extension View {
    /// Every navigation stack can reach the same detail screens.
    func appDestinations() -> some View {
        navigationDestination(for: SessionLink.self) { SessionSummaryView(sessionID: $0.id) }
            .navigationDestination(for: SwingLink.self) { SwingAnalysisView(link: $0) }
            .navigationDestination(for: CompareLink.self) { CompareSwingsView(link: $0) }
            .navigationDestination(for: CameraLink.self) { _ in CameraAnalysisView() }
            .navigationDestination(for: DeviceLink.self) { DeviceDetailView(source: $0.source) }
    }
}
