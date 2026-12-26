import AVFAudio
import Foundation

/// Shares the app's one audio session between feedback and the metronome.
///
/// The session is active only while something audible is playing, so other audio returns to full volume
/// between swings. Runs off the main thread because activation can block.
actor AudioSessionCoordinator {
    enum Client: Sendable { case feedback, metronome }

    static let shared = AudioSessionCoordinator()
    private var clients: Set<Client> = []

    func activate(_ client: Client) throws {
        clients.insert(client)
        #if os(iOS)
        do {
            try applyCategory()
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            clients.remove(client)
            throw error
        }
        #endif
    }

    func deactivate(_ client: Client) {
        guard clients.remove(client) != nil else { return }
        #if os(iOS)
        if clients.isEmpty {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } else {
            try? applyCategory()
        }
        #endif
    }

    #if os(iOS)
    /// Speech ducks music; metronome clicks play alongside it.
    private func applyCategory() throws {
        try AVAudioSession.sharedInstance().setCategory(
            .playback, mode: .default, options: clients.contains(.feedback) ? [.duckOthers] : [.mixWithOthers])
    }
    #endif

    /// Added to beat times so visuals match what is heard, notably on Bluetooth headphones.
    static var outputLatency: TimeInterval {
        #if os(iOS)
        AVAudioSession.sharedInstance().outputLatency
        #else
        0
        #endif
    }
}

/// System audio events both players need, delivered on the main actor.
@MainActor
final class AudioEventObserver {
    enum Event: Sendable { case interruptionBegan, interruptionEnded(shouldResume: Bool), outputChanged, servicesReset }
    private var tokens: [any NSObjectProtocol] = []

    init(handler: @escaping @MainActor @Sendable (Event) -> Void) {
        func observe(_ name: Notification.Name, object: Any? = nil, _ event: @escaping @Sendable (Notification) -> Event?) {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { note in
                guard let event = event(note) else { return }
                Task { @MainActor in handler(event) }
            })
        }
        #if os(iOS)
        observe(AVAudioSession.mediaServicesWereResetNotification) { _ in .servicesReset }
        observe(AVAudioSession.routeChangeNotification) { note in
            // The system pauses players when headphones go away.
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let reason = AVAudioSession.RouteChangeReason(rawValue: raw)
            return reason == .oldDeviceUnavailable || reason == .newDeviceAvailable ? .outputChanged : nil
        }
        observe(AVAudioSession.interruptionNotification) { note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return nil }
            if type == .began { return .interruptionBegan }
            let options = AVAudioSession.InterruptionOptions(
                rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            return .interruptionEnded(shouldResume: options.contains(.shouldResume))
        }
        #endif
    }

    isolated deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}
