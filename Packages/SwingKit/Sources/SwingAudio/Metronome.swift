import AVFAudio
import Foundation
import Observation
import SwingCore

/// Beat positions of one metronome cycle in audio frames.
struct MetronomeSchedule: Sendable, Equatable {
    static let toneDuration = 0.09

    let sampleRate: Double
    let sound: MetronomeSound
    let topFrame: Int
    let impactFrame: Int
    let cycleFrames: Int
    var takeawayFrame: Int { 0 }

    /// Out-of-range settings are clamped to values that can be played.
    init(_ settings: MetronomeSettings, sampleRate: Double) {
        func clamp(_ v: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            v.isFinite ? min(range.upperBound, max(range.lowerBound, v)) : fallback
        }
        let ratio = clamp(settings.ratio, 0.5...10, 3)
        let swing = clamp(settings.swingDuration, 0.3...6, 1.1)
        // The impact tone must end before the next takeaway.
        let rest = clamp(settings.restDuration, Self.toneDuration...30, 2)
        self.sampleRate = sampleRate
        sound = settings.sound
        topFrame = Int((swing * ratio / (ratio + 1) * sampleRate).rounded())
        impactFrame = Int((swing * sampleRate).rounded())
        cycleFrames = Int(((swing + rest) * sampleRate).rounded())
    }

    func frame(of beat: Metronome.Beat) -> Int {
        switch beat {
        case .takeaway: takeawayFrame
        case .top: topFrame
        case .impact: impactFrame
        }
    }

    /// The latest beat at or before a frame counted from the first takeaway.
    func beat(at frame: Int) -> Metronome.Beat? {
        guard frame >= 0 else { return nil }
        let position = frame % cycleFrames
        return position >= impactFrame ? .impact : position >= topFrame ? .top : .takeaway
    }

    /// First beat strictly after `frame`.
    func next(after frame: Int) -> (beat: Metronome.Beat, frame: Int) {
        guard frame >= 0 else { return (.takeaway, 0) }
        let start = frame - frame % cycleFrames
        for beat in [Metronome.Beat.top, .impact] where start + self.frame(of: beat) > frame { return (beat, start + self.frame(of: beat)) }
        return (.takeaway, start + cycleFrames)
    }

    /// One full cycle of audio. Looping it keeps every beat sample-accurate with no timers involved.
    func renderCycle() -> [Float] {
        var samples = [Float](repeating: 0, count: cycleFrames)
        for (beat, frequency) in [(Metronome.Beat.takeaway, 660.0), (.top, 880), (.impact, 1320)] {
            let tone = switch sound {
            case .tones: ToneSynth.render(
                [.init(frequency: frequency, amplitude: 0.6, decay: 0.03), .init(frequency: frequency * 2, amplitude: 0.15, decay: 0.015)],
                duration: Self.toneDuration, sampleRate: sampleRate)
            case .wood: ToneSynth.render(ToneSynth.woodBlock(frequency), duration: Self.toneDuration, sampleRate: sampleRate, attack: 0.0005)
            }
            for (i, value) in tone.enumerated() where frame(of: beat) + i < cycleFrames { samples[frame(of: beat) + i] += value }
        }
        return samples
    }
}

/// Three-tone tempo trainer: takeaway, top, impact, rest.
@MainActor @Observable
public final class Metronome {
    public enum Beat: Sendable { case takeaway, top, impact }
    public private(set) var isRunning = false
    /// Updates as each tone is heard; nil until the first one.
    public private(set) var lastBeat: Beat?

    @ObservationIgnored private let loop = LoopPlayer()
    @ObservationIgnored private var token = 0
    @ObservationIgnored private var observer: AudioEventObserver?
    @ObservationIgnored private var playback: Task<Void, Never>?
    @ObservationIgnored private var isInterrupted = false
    @ObservationIgnored private var request: (settings: MetronomeSettings, volume: Double)?

    public init() {
        observer = AudioEventObserver { [weak self] in self?.handle($0) }
    }

    /// Restarts with new settings when already running.
    public func start(_ settings: MetronomeSettings, volume: Double) {
        request = (settings, volume)
        isRunning = true
        isInterrupted = false
        restart()
    }

    public func stop() {
        request = nil
        isRunning = false
        let halted = halt()
        Task {
            await halted.value // the sound ends before the session does
            guard !isRunning else { return }
            await AudioSessionCoordinator.shared.deactivate(.metronome)
        }
    }

    @discardableResult
    private func halt() -> Task<Void, Never> {
        playback?.cancel()
        playback = nil
        lastBeat = nil
        return Task { [loop, token] in await loop.stop(token) }
    }

    private func restart() {
        halt()
        guard let request else { return }
        token += 1
        let current = token
        playback = Task { [weak self, loop] in
            do {
                try await AudioSessionCoordinator.shared.activate(.metronome)
                try Task.checkCancellation()
                let schedule = MetronomeSchedule(request.settings, sampleRate: Double(Self.sampleRate))
                let wav = ToneSynth.wav(schedule.renderCycle(), sampleRate: Self.sampleRate)
                try await loop.start(wav, volume: Float(min(1, max(0, request.volume))), token: current)
                await self?.followBeats(schedule)
            } catch is CancellationError {
            } catch { if self?.token == current { self?.stop() } }
        }
    }

    private static let sampleRate = 44_100

    /// Reads the audio device's own clock, so the display cannot drift from the sound.
    private func followBeats(_ schedule: MetronomeSchedule) async {
        while !Task.isCancelled {
            var wait = 0.02
            if let elapsed = await loop.elapsed(), !Task.isCancelled {
                let heard = Int(((elapsed - AudioSessionCoordinator.outputLatency) * schedule.sampleRate).rounded(.down))
                let beat = schedule.beat(at: heard)
                if beat != lastBeat { lastBeat = beat }
                wait = Double(schedule.next(after: heard).frame - heard) / schedule.sampleRate
            }
            // Short sleeps bound the error from timer coalescing and route latency changes.
            try? await Task.sleep(for: .seconds(min(0.1, max(0.002, wait))), tolerance: .milliseconds(2))
        }
    }

    private func handle(_ event: AudioEventObserver.Event) {
        guard isRunning else { return }
        switch event {
        case .interruptionBegan:
            isInterrupted = true
            halt()
        // Without the system's go-ahead the golfer has moved on to other audio.
        case .interruptionEnded(let shouldResume):
            isInterrupted = false
            if shouldResume { restart() } else { stop() }
        // Without headphones the clicks would suddenly come from the speaker.
        case .outputLost: stop()
        case .outputAdded, .servicesReset: if !isInterrupted { restart() }
        }
    }
}
