import AVFAudio
import Foundation

/// Original synthesized sounds; no audio assets are bundled.
enum ToneSynth {
    struct Partial: Sendable {
        var frequency: Double
        var amplitude: Double
        /// Seconds from the start of the sound.
        var onset = 0.0
        /// Exponential decay time constant, seconds.
        var decay: Double
    }

    /// Two rising struck-bar notes, a fifth apart, each with a quiet inharmonic overtone.
    static let chime: [Partial] = [
        Partial(frequency: 740, amplitude: 0.36, decay: 0.10),
        Partial(frequency: 740 * 2.76, amplitude: 0.07, decay: 0.035),
        Partial(frequency: 1110, amplitude: 0.36, onset: 0.09, decay: 0.14),
        Partial(frequency: 1110 * 2.76, amplitude: 0.05, onset: 0.09, decay: 0.04),
    ]
    static let chimeDuration = 0.55

    /// A struck wooden block: one main note with two short, unrelated overtones.
    static func woodBlock(_ frequency: Double) -> [Partial] {
        [Partial(frequency: frequency, amplitude: 0.55, decay: 0.022),
         Partial(frequency: frequency * 2.57, amplitude: 0.22, decay: 0.009),
         Partial(frequency: frequency * 4.93, amplitude: 0.12, decay: 0.003)]
    }

    /// A soft attack and faded tail avoid clicks.
    static func render(_ partials: [Partial], duration: Double, sampleRate: Double, attack: Double = 0.003) -> [Float] {
        let count = max(0, Int((duration * sampleRate).rounded()))
        let release = 0.01
        return (0..<count).map { i in
            let t = Double(i) / sampleRate
            var value = 0.0
            for p in partials where t >= p.onset {
                let local = t - p.onset
                value += p.amplitude * min(1, local / attack) * exp(-local / p.decay) * sin(2 * .pi * p.frequency * local)
            }
            return Float(value * min(1, (duration - t) / release))
        }
    }

    /// 16-bit mono WAV file contents.
    static func wav(_ samples: [Float], sampleRate: Int) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let size = samples.count * 2
        data.append(contentsOf: "RIFF".utf8); append(UInt32(36 + size)); data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: "data".utf8); append(UInt32(size))
        for sample in samples { append(Int16((min(1, max(-1, sample)) * 32_767).rounded())) }
        return data
    }
}
