import Observation
import SwiftUI
import SwingCore

enum AppTab: String, Hashable { case practice, progress, sessions, profile }

/// App-wide navigation state.
@MainActor @Observable
final class Router {
    var tab: AppTab = LaunchOptions.startTab ?? .practice
    /// Presents the summary after a session ends, however it was stopped.
    var finishedSession: SessionLink?
    /// Sheets that present errors themselves; the root stays quiet while any is open.
    var openSheets = 0
    /// Camera mode is on screen; nobody touches a phone on a tripod.
    var isCameraOpen = false
    /// Drill chosen for the current or next session.
    var drill: Drill?
    var practicePath = NavigationPath()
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
struct GoalLink: Hashable {}
struct DrillLibraryLink: Hashable {}
struct DrillLink: Hashable { let drill: Drill }
struct DevicesLink: Hashable {}
struct MeasurementLink: Hashable { let kind: MetricKind; let scope: ProgressScope }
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
            .navigationDestination(for: GoalLink.self) { _ in GoalView() }
            .navigationDestination(for: DrillLibraryLink.self) { _ in DrillLibraryView() }
            .navigationDestination(for: DrillLink.self) { DrillDetailView(drill: $0.drill) }
            .navigationDestination(for: MeasurementLink.self) { MeasurementView(link: $0) }
            .navigationDestination(for: DevicesLink.self) { _ in DevicesView() }
            .navigationDestination(for: DeviceLink.self) { DeviceDetailView(source: $0.source) }
    }
}
