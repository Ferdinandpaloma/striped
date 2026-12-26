#if os(iOS)
import AVFAudio
import Foundation
import Speech
import SwingCore
import UIKit

/// Listens for a club name during practice. Audio is recognized on this iPhone only and never stored.
///
/// A name counts once the golfer has paused after it, so names inside a conversation are mostly ignored.
/// The microphone runs for the whole session: iOS does not allow an app to turn it on again in the background.
@MainActor
public final class ShotLabelListener: ShotLabelListening {
    /// Silence after a club name before it counts.
    private static let settleTime: TimeInterval = 0.7
    /// Recognition starts over this often, so conversation does not pile up in one transcript.
    private static let longestRequest: TimeInterval = 50
    /// Requests that end sooner than this count as failures and slow the next attempt down.
    private static let shortestRequest: TimeInterval = 2

    private let microphone = Microphone()
    private var recognizer: SFSpeechRecognizer?
    private var onLabel: (@MainActor (String, Club) -> Void)?
    /// Changes with every start and stop.
    private var generation = 0

    private var recognition: SFSpeechRecognitionTask?
    private var requestID = 0
    private var requestStart = 0.0
    private var transcript = ""
    private var failures = 0
    private var settle: Task<Void, Never>?
    private var renewal: Task<Void, Never>?

    private var isInterrupted = false
    private var repair: Task<Void, Never>?
    /// Keeps microphone starts and stops in order.
    private var work: Task<Void, Never>?
    private var observer: AudioEventObserver?
    private var tokens: [any NSObjectProtocol] = []

    public init() {
        observer = AudioEventObserver { [weak self] in self?.handle($0) }
        for name in [Notification.Name.AVAudioEngineConfigurationChange, UIApplication.didBecomeActiveNotification] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { @Sendable [weak self] _ in
                Task { @MainActor in self?.checkMicrophone(after: 0.5) }
            })
        }
    }

    isolated deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

    public func start(onLabel: @escaping @MainActor (String, Club) -> Void) async throws {
        stop()
        let current = generation
        guard await Self.requestSpeechAccess() == .authorized else {
            throw SwingError.permissionDenied("To use spoken club names, turn on Speech Recognition for Swingwright in Settings.")
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw SwingError.permissionDenied("To use spoken club names, turn on Microphone for Swingwright in Settings.")
        }
        guard let recognizer = Self.onDeviceRecognizer() else {
            throw SwingError.invalidState("This iPhone cannot recognize English speech offline yet. Turn on Dictation and add English in Settings > General > Keyboard, then try again.")
        }
        guard current == generation else { return }
        self.recognizer = recognizer
        self.onLabel = onLabel
        isInterrupted = false
        failures = 0
        if let problem = await openMicrophone() {
            guard current == generation else { return }
            stop()
            throw SwingError.invalidState("The microphone could not start, so spoken club names are off for this session. \(problem.localizedDescription)")
        }
        guard current == generation else { return }
        listen()
    }

    public func stop() {
        generation += 1
        guard onLabel != nil else { return }
        onLabel = nil
        recognizer = nil
        repair?.cancel()
        endRequest()
        closeMicrophone()
    }

    // MARK: Permission

    private nonisolated static func requestSpeechAccess() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    /// Club names are English; the golfer's own variety of English comes first.
    private static func onDeviceRecognizer() -> SFSpeechRecognizer? {
        let preferred = Locale.preferredLanguages.filter { $0.hasPrefix("en") }
        for identifier in preferred + ["en-US", "en-GB"] {
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier)), recognizer.supportsOnDeviceRecognition {
                return recognizer
            }
        }
        return nil
    }

    // MARK: Microphone

    private func openMicrophone() async -> (any Error)? {
        let previous = work
        let opening = Task { [microphone] () -> (any Error)? in
            await previous?.value
            do { try await microphone.open(); return nil } catch { return error }
        }
        work = Task { _ = await opening.value }
        return await opening.value
    }

    private func closeMicrophone() {
        let previous = work
        work = Task { [microphone] in
            await previous?.value
            await microphone.close()
        }
    }

    private func handle(_ event: AudioEventObserver.Event) {
        guard onLabel != nil else { return }
        switch event {
        case .interruptionBegan:
            isInterrupted = true
            repair?.cancel()
            endRequest()
            closeMicrophone()
        case .interruptionEnded:
            isInterrupted = false
            checkMicrophone(after: 0.5)
        case .outputLost, .outputAdded:
            checkMicrophone(after: 0.5)
        case .servicesReset:
            endRequest()
            closeMicrophone()
            checkMicrophone(after: 1)
        }
    }

    /// Reopens the microphone when a call, a route change or a system restart has stopped it.
    private func checkMicrophone(after delay: TimeInterval) {
        guard onLabel != nil else { return }
        repair?.cancel()
        repair = Task { [weak self] in
            var delay = delay
            while true {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, onLabel != nil else { return }
                // The end of an interruption is not always announced; an active app may try.
                if isInterrupted, UIApplication.shared.applicationState != .active { return }
                if await microphone.isWorking { return }
                guard !Task.isCancelled else { return }
                let current = generation
                let problem = await openMicrophone()
                guard current == generation, onLabel != nil else { return }
                if problem == nil {
                    isInterrupted = false
                    return listen()
                }
                delay = min(30, max(2, delay * 2))
            }
        }
    }

    // MARK: Recognition

    private func listen() {
        guard let recognizer, onLabel != nil else { return }
        endRequest()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = false
        request.taskHint = .confirmation
        request.contextualStrings = ShotLabelParser.hints
        requestStart = ProcessInfo.processInfo.systemUptime
        microphone.feed(request)
        let id = requestID
        recognition = recognizer.recognitionTask(with: request, resultHandler: Self.handler { [weak self] text, hasEnded in
            Task { @MainActor in self?.heard(text, hasEnded: hasEnded, request: id) }
        })
        renew(after: Self.longestRequest)
    }

    private func endRequest() {
        requestID += 1
        transcript = ""
        settle?.cancel()
        renewal?.cancel()
        microphone.feed(nil)
        recognition?.cancel()
        recognition = nil
    }

    private func renew(after delay: TimeInterval) {
        renewal?.cancel()
        renewal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.listen()
        }
    }

    /// Speech calls back on its own queue, so this must not inherit the main actor.
    private nonisolated static func handler(_ report: @escaping @Sendable (String?, Bool) -> Void)
        -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in report(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true) }
    }

    private func heard(_ text: String?, hasEnded: Bool, request: Int) {
        guard request == requestID else { return }
        if let text, text != transcript {
            transcript = text
            settle?.cancel()
            if let match = ShotLabelParser.parse(text) {
                settle = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Self.settleTime))
                    guard !Task.isCancelled else { return }
                    self?.accept(match)
                }
            }
        }
        guard hasEnded else { return }
        if let match = ShotLabelParser.parse(transcript) { return accept(match) }
        // Ending after a while of silence is normal; ending at once means recognition is not available right now.
        let isEarly = ProcessInfo.processInfo.systemUptime - requestStart < Self.shortestRequest
        failures = isEarly ? min(failures + 1, 6) : 0
        renew(after: isEarly ? 0.25 * pow(2, Double(failures)) : 0.05)
    }

    private func accept(_ match: (label: String, club: Club)) {
        failures = 0
        onLabel?(match.label, match.club)
        listen() // a fresh transcript, so the same words count only once
    }
}

/// The microphone, away from the main thread.
private actor Microphone {
    /// Hands audio to the current request from the audio thread.
    private final class Feed: @unchecked Sendable {
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?

        func set(_ next: SFSpeechAudioBufferRecognitionRequest?) {
            let old = lock.withLock { let old = request; request = next; return old }
            old?.endAudio()
        }
        func append(_ buffer: AVAudioPCMBuffer) { lock.withLock { request?.append(buffer) } }
    }

    private nonisolated let feed = Feed()
    private var engine: AVAudioEngine?
    private var format: AVAudioFormat?

    /// False when the engine stopped or the input changed under it.
    var isWorking: Bool {
        guard let engine, engine.isRunning else { return false }
        return engine.inputNode.outputFormat(forBus: 0) == format
    }

    nonisolated func feed(_ request: SFSpeechAudioBufferRecognitionRequest?) { feed.set(request) }

    /// Always starts with a new engine: an existing one keeps the format of the previous route.
    func open() async throws {
        stopEngine()
        try await AudioSessionCoordinator.shared.activate(.listening)
        do {
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            // Tapping an input without a format raises an exception that cannot be caught.
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw SwingError.invalidState("No microphone is available.")
            }
            let feed = feed
            if #available(iOS 27.0, *) {
                try input.installAudioTap(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in
                    feed.append(AVAudioPCMBuffer(copying: buffer))
                }
            } else {
                input.installTap(onBus: 0, bufferSize: 4_096, format: format) { @Sendable buffer, _ in feed.append(buffer) }
            }
            engine.prepare()
            try engine.start()
            self.engine = engine
            self.format = format
        } catch {
            await AudioSessionCoordinator.shared.deactivate(.listening)
            throw error
        }
    }

    func close() async {
        stopEngine()
        await AudioSessionCoordinator.shared.deactivate(.listening)
    }

    private func stopEngine() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        format = nil
    }
}
#endif
