import AVFAudio
import Foundation

/// Shares the app's one audio session between everything that plays or listens.
///
/// The session is active only while it is needed, so other audio returns to full volume between swings. Runs off
/// the main thread because activation can block.
actor AudioSessionCoordinator {
    enum Client: Sendable { case feedback, metronome, cue, listening }

    /// How the session treats other audio.
    enum Profile: Sendable, Equatable {
        /// Spoken results lower music while they play.
        case duck
        /// Plays alongside music.
        case mix
        /// Plays and listens. Uses the headphones' microphone when there is one: the iPhone may be in a pocket.
        case record

        /// Other audio stays lowered until the session is deactivated, so ducking is only for feedback on its own.
        /// With the metronome or the microphone running, that could be the whole practice.
        init(_ clients: Set<Client>) {
            self = clients.contains(.listening) ? .record : clients == [.feedback] ? .duck : .mix
        }
    }

    static let shared = AudioSessionCoordinator()
    private var clients: Set<Client> = []
    private var applied: Profile?

    func activate(_ client: Client) throws {
        let isNew = clients.insert(client).inserted
        #if os(iOS)
        do {
            try apply(Profile(clients))
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            if isNew { clients.remove(client) }
            if !clients.isEmpty { try? apply(Profile(clients)) }
            throw error
        }
        #endif
    }

    func deactivate(_ client: Client) {
        guard clients.remove(client) != nil else { return }
        #if os(iOS)
        if clients.isEmpty {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } else if applied == .record {
            // Lets headphones return to full quality. Other changes wait, because they could interrupt what is playing.
            try? apply(Profile(clients))
        }
        #endif
    }

    /// The system audio service restarted and forgot the category.
    func reset() { applied = nil }

    #if os(iOS)
    private func apply(_ profile: Profile) throws {
        guard profile != applied else { return }
        let session = AVAudioSession.sharedInstance()
        switch profile {
        case .duck: try session.setCategory(.playback, mode: .default, options: [.duckOthers])
        case .mix: try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        case .record:
            var options: AVAudioSession.CategoryOptions = [.mixWithOthers, .allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker]
            if #available(iOS 26.0, *) { options.insert(.bluetoothHighQualityRecording) }
            try session.setCategory(.playAndRecord, mode: .default, options: options)
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        }
        applied = profile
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

/// System audio events that players and the microphone need, delivered on the main actor.
@MainActor
final class AudioEventObserver {
    enum Event: Sendable {
        case interruptionBegan, interruptionEnded(shouldResume: Bool)
        /// Headphones went away; the system pauses players.
        case outputLost
        case outputAdded, servicesReset
    }
    private var tokens: [any NSObjectProtocol] = []

    init(handler: @escaping @MainActor @Sendable (Event) -> Void) {
        func observe(_ name: Notification.Name, object: Any? = nil, _ event: @escaping @Sendable (Notification) -> Event?) {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { note in
                guard let event = event(note) else { return }
                Task { @MainActor in handler(event) }
            })
        }
        #if os(iOS)
        observe(AVAudioSession.mediaServicesWereResetNotification) { _ in
            Task { await AudioSessionCoordinator.shared.reset() }
            return .servicesReset
        }
        observe(AVAudioSession.routeChangeNotification) { note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            switch AVAudioSession.RouteChangeReason(rawValue: raw) {
            case .oldDeviceUnavailable: return .outputLost
            case .newDeviceAvailable: return .outputAdded
            default: return nil
            }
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
