import AVFAudio
import Foundation

/// Plays the swing chime away from the main thread.
///
/// Uses `AVAudioPlayer` rather than `AVAudioEngine`: setting up an engine aborts the whole process when the
/// system audio service stalls, and a missing chime must never cost the golfer a session.
actor ChimePlayer {
    private var player: AVAudioPlayer?

    func prepare() {
        if player == nil { player = Self.player(ToneSynth.chime, duration: ToneSynth.chimeDuration) }
    }

    private static func player(_ partials: [ToneSynth.Partial], duration: Double) -> AVAudioPlayer? {
        let rate = 44_100
        let samples = ToneSynth.render(partials, duration: duration, sampleRate: Double(rate))
        return try? AVAudioPlayer(data: ToneSynth.wav(samples, sampleRate: rate))
    }

    /// False when the chime could not start.
    func play(volume: Float) -> Bool {
        prepare()
        guard let player else { return false }
        player.volume = volume
        player.currentTime = 0
        return player.play()
    }

    /// Plays another short sound instead of the chime.
    func play(_ partials: [ToneSynth.Partial], duration: Double, volume: Float) -> Bool {
        player = Self.player(partials, duration: duration)
        return play(volume: volume)
    }

    func stop() { player?.stop() }

    /// Players are invalid after the system audio service restarts.
    func reset() { player = nil }
}
