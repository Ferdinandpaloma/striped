import AVFAudio
import Foundation

/// Plays the swing chime away from the main thread.
///
/// Uses `AVAudioPlayer` rather than `AVAudioEngine`: setting up an engine aborts the whole process when the
/// system audio service stalls, and a missing chime must never cost the golfer a session.
actor ChimePlayer {
    private var player: AVAudioPlayer?

    func prepare() {
        guard player == nil else { return }
        let rate = 44_100
        let samples = ToneSynth.render(ToneSynth.chime, duration: ToneSynth.chimeDuration, sampleRate: Double(rate))
        player = try? AVAudioPlayer(data: ToneSynth.wav(samples, sampleRate: rate))
    }

    /// False when the chime could not start.
    func play(volume: Float) -> Bool {
        prepare()
        guard let player else { return false }
        player.volume = volume
        player.currentTime = 0
        return player.play()
    }

    func stop() { player?.stop() }

    /// Players are invalid after the system audio service restarts.
    func reset() { player = nil }
}
