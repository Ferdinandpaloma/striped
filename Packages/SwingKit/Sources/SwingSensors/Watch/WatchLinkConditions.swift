import SwingCore

/// Maps WatchConnectivity facts to a status with a next step the golfer can take.
struct WatchLinkConditions: Sendable, Equatable {
    var isActivated: Bool
    var isPaired: Bool
    var isInstalled: Bool
    var isReachable: Bool
    /// Workout access lets the iPhone open the watch app.
    var canWake: Bool
    /// Phase of the session on the iPhone, nil when idle.
    var phase: WatchStatus.Phase?
    /// The watch has confirmed the current session.
    var hasJoined: Bool
    var isReceiving: Bool
    /// Compared with this app; nil until the watch has reported.
    var watchApp: AppMatch?
    /// The watch reports a recording that this iPhone is not running.
    var isRecordingAlone = false

    enum AppMatch: Sendable, Equatable {
        case same, different
        init(watch: String?, phone: String?) { self = watch != nil && watch == phone ? .same : .different }
    }

    var state: ConnectionState {
        guard isActivated, isPaired, isInstalled else { return .disconnected }
        switch phase {
        case .recording:
            if isReceiving { return .streaming }
            return hasJoined ? .reconnecting : .disconnected
        case .paused where hasJoined:
            return .ready
        default:
            return isReachable || canWake ? .ready : .disconnected
        }
    }

    var detail: String? {
        if !isActivated { return "Checking for your watch." }
        if !isPaired { return "Pair an Apple Watch in the Watch app on this iPhone." }
        if !isInstalled { return "Install Swingwright on your watch: open the Watch app, scroll to Available Apps and tap Install." }
        switch phase {
        case .recording:
            if isReceiving { return versionNote }
            if hasJoined, isReachable { return "No motion from the watch right now. It keeps recording, and missed swings are added when they arrive." }
            return hasJoined
                ? "The watch is out of reach. It keeps recording, and missed swings are added when it reconnects."
                : "Waiting for the watch. Open Swingwright on it, and check that Bluetooth is on and the watch is unlocked."
        case .paused:
            return versionNote
        default:
            if isRecordingAlone { return "The watch is still recording an earlier session. Stop it on the watch; its swings are added afterwards." }
            if let versionNote { return versionNote }
            if isReachable { return nil }
            return canWake
                ? "Swingwright will open on your watch when you start."
                : "Open Swingwright on your watch, or allow workout access so it can open by itself."
        }
    }

    private var versionNote: String? {
        watchApp == .different
            ? "The watch app is a different version. Update Swingwright in the Watch app on this iPhone, or some features may not work." : nil
    }
}
