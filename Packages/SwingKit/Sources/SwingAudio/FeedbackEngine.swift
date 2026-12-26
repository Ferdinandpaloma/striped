import AVFoundation
import Foundation
import SwingCore

/// Chime and spoken results after each swing. A new swing cuts off whatever is still being said.
///
/// Nothing plays between cues; it never plays silence to stay alive in the background.
@MainActor
public final class FeedbackEngine: FeedbackDelivering {
    private struct Cue { var phrase: String?; var volume: Float }

    private let chime = ChimePlayer()
    private let synthesizer = AVSpeechSynthesizer()
    private let speechDelegate = SpeechDelegate()
    /// Identifies the newest cue; callbacks from older ones are ignored.
    private var generation = 0
    private var currentUtterance: ObjectIdentifier?
    private var observer: AudioEventObserver?

    public init() {
        synthesizer.delegate = speechDelegate
        speechDelegate.onEnd = { [weak self] id in
            guard let self, id == currentUtterance else { return }
            finish()
        }
        observer = AudioEventObserver { [weak self] in self?.handle($0) }
    }

    public func sessionStarted(settings: UserSettings) { Task { await chime.prepare() } }

    /// The last result finishes playing.
    public func sessionStopped() {}

    public func swingCompleted(_ swing: SwingRecord, settings: UserSettings) {
        let phrase = SpokenFeedback.phrase(for: swing, settings: settings)
        let playsChime = settings.audio.chimeEnabled
        let volume = Float(min(1, max(0, settings.audio.volume)))
        guard volume > 0, playsChime || phrase != nil else { return }
        silence()
        generation += 1
        let current = generation
        Task {
            do { try await AudioSessionCoordinator.shared.activate(.feedback) } catch { return } // e.g. during a call
            guard current == generation else { return }
            let cue = Cue(phrase: phrase, volume: volume)
            if playsChime, await chime.play(volume: volume) {
                try? await Task.sleep(for: .seconds(ToneSynth.chimeDuration))
            }
            guard current == generation else { return }
            speak(cue)
        }
    }

    // MARK: Playback

    private func speak(_ cue: Cue) {
        guard let phrase = cue.phrase else { return finish() }
        let utterance = AVSpeechUtterance(string: phrase)
        // Phrases are English, so use the golfer's English voice where there is one.
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        utterance.voice = AVSpeechSynthesisVoice(language: language.hasPrefix("en") ? language : "en-US")
        utterance.volume = cue.volume
        currentUtterance = ObjectIdentifier(utterance)
        synthesizer.speak(utterance)
    }

    private func silence() {
        currentUtterance = nil
        Task { await chime.stop() }
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    private func finish() {
        currentUtterance = nil
        let current = generation
        Task {
            guard current == generation else { return }
            await AudioSessionCoordinator.shared.deactivate(.feedback)
        }
    }

    private func handle(_ event: AudioEventObserver.Event) {
        switch event {
        case .interruptionBegan:
            // An old result is not worth resuming; the next swing reactivates the session.
            silence()
            generation += 1
            finish()
        case .interruptionEnded, .outputChanged:
            break
        case .servicesReset:
            silence()
            generation += 1
            Task { await chime.reset() }
        }
    }
}

private final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    /// Set once before any speech.
    @MainActor var onEnd: ((ObjectIdentifier) -> Void)?

    private func ended(_ utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in onEnd?(id) }
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { ended(utterance) }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { ended(utterance) }
}
