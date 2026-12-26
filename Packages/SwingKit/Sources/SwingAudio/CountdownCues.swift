import AVFAudio
import Foundation

/// Short tones for a golfer who cannot see the screen, for example in front of the back camera.
@MainActor
public final class CountdownCues {
    public enum Cue: Sendable { case tick, start, end }

    private let player = ChimePlayer()
    private var release: Task<Void, Never>?

    public init() {}

    public func play(_ cue: Cue, volume: Double) {
        guard volume > 0 else { return }
        release?.cancel()
        release = Task { [player] in
            do { try await AudioSessionCoordinator.shared.activate(.cue) } catch { return }
            _ = await player.play(cue.partials, duration: cue.duration, volume: Float(min(1, volume)))
            // Stays active between ticks, so the first milliseconds of each are not cut off.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await AudioSessionCoordinator.shared.deactivate(.cue)
        }
    }
}

extension CountdownCues.Cue {
    var partials: [ToneSynth.Partial] {
        switch self {
        case .tick: [.init(frequency: 620, amplitude: 0.5, decay: 0.04)]
        case .start: [.init(frequency: 930, amplitude: 0.5, decay: 0.16), .init(frequency: 1860, amplitude: 0.1, decay: 0.06)]
        case .end: [.init(frequency: 930, amplitude: 0.45, decay: 0.08), .init(frequency: 620, amplitude: 0.45, onset: 0.12, decay: 0.12)]
        }
    }
    var duration: Double { self == .tick ? 0.15 : 0.5 }
}
