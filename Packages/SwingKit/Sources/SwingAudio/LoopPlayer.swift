import AVFAudio
import Foundation
import SwingCore

/// Loops one sound away from the main thread. See `ChimePlayer` for why this is not an `AVAudioEngine`.
///
/// Every start has a token. Stopping a token also cancels its start if that has not run yet, so quick
/// start/stop taps cannot leave a loop playing.
actor LoopPlayer {
    private var player: AVAudioPlayer?
    private var startTime: TimeInterval = 0
    private var token = 0
    private var lastStopped = 0

    func start(_ wav: Data, volume: Float, token: Int) throws {
        guard token > lastStopped else { throw CancellationError() }
        player?.stop()
        let player = try AVAudioPlayer(data: wav)
        player.numberOfLoops = -1
        player.volume = volume
        player.prepareToPlay()
        startTime = player.deviceCurrentTime + 0.05
        guard player.play(atTime: startTime) else { throw SwingError.invalidState("The metronome could not start.") }
        self.player = player
        self.token = token
    }

    /// Seconds since the first sample, on the audio device's clock. Negative just before it sounds;
    /// nil when not playing.
    func elapsed() -> TimeInterval? {
        guard let player, player.isPlaying else { return nil }
        return player.deviceCurrentTime - startTime
    }

    func stop(_ token: Int) {
        lastStopped = max(lastStopped, token)
        guard token >= self.token else { return }
        player?.stop()
        player = nil
    }
}
