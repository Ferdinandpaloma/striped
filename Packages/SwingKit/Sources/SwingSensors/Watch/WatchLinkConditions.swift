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
            if isReceiving { return nil }
            return hasJoined
                ? "The watch is out of reach. It keeps recording, and missed swings are added when it reconnects."
                : "Waiting for the watch. Open Swingwright on it, and check that Bluetooth is on and the watch is unlocked."
        case .paused:
            return nil
        default:
            if isReachable { return nil }
            return canWake
                ? "Swingwright will open on your watch when you start."
                : "Open Swingwright on your watch, or allow workout access so it can open by itself."
        }
    }
}
