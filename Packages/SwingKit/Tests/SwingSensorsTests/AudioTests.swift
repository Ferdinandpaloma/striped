import AVFAudio
import Foundation
import Testing
@testable import SwingAudio
import SwingCore

@Suite struct SpokenFeedbackTests {
    private func swing(_ values: [MetricKind: Double], confidence: Double = 0.9, provenance: MetricProvenance = .calculated) -> SwingRecord {
        SwingRecord(sessionID: UUID(), index: 1, date: Date(), club: .driver,
                    timeline: SwingTimeline(address: 0, takeaway: 1, backswing: 1.1, top: 1.8, transition: 1.81, downswing: 1.85,
                                            impact: 2.07, followThrough: 2.1, finish: 2.6),
                    metrics: values.map { Metric(kind: $0.key, value: $0.value, provenance: provenance, confidence: confidence, sources: [.watch]) },
                    quality: [], confidence: confidence)
    }

    private func settings(_ spoken: [MetricKind], warnings: Bool = false) -> UserSettings {
        var s = UserSettings()
        s.audio.spokenMetrics = spoken
        s.audio.warningsEnabled = warnings
        return s
    }

    @Test func numbersReadNaturally() {
        #expect(SpokenFeedback.words(2.9, decimals: 1) == "two point nine")
        #expect(SpokenFeedback.words(3.04, decimals: 1) == "three")
        #expect(SpokenFeedback.words(0.05, decimals: 2) == "zero point zero five")
        #expect(SpokenFeedback.words(1.996, decimals: 2) == "two")
        #expect(SpokenFeedback.words(-0.01, decimals: 1) == "zero")
        #expect(SpokenFeedback.words(-12, decimals: 0) == "minus twelve")
        #expect(SpokenFeedback.words(1345, decimals: 0) == "one thousand three hundred forty-five")
        #expect(SpokenFeedback.words(.nan, decimals: 1) == "out of range")
    }

    @Test func readsMetricsInOrderAndSkipsMissing() {
        let s = swing([.tempoRatio: 2.9, .hipTurnBackswing: 45])
        #expect(SpokenFeedback.phrase(for: s, settings: settings([.tempoRatio])) == "Tempo two point nine to one.")
        #expect(SpokenFeedback.phrase(for: s, settings: settings([.hipTurnBackswing, .headYawRange, .tempoRatio]))
            == "Hip turn forty-five degrees. Tempo two point nine to one.")
    }

    @Test func neverInventsMissingValues() {
        #expect(SpokenFeedback.phrase(for: swing([:]), settings: settings([.tempoRatio])) == "Swing recorded, no reading available.")
        #expect(SpokenFeedback.phrase(for: swing([:]), settings: settings([])) == nil)
        var off = settings([.tempoRatio])
        off.audio.speechEnabled = false
        #expect(SpokenFeedback.phrase(for: swing([.tempoRatio: 3]), settings: off) == nil)
    }

    @Test func marksEstimatesAndDirection() {
        let s = swing([.peakWristSpeed: 8.26, .hipToWristLag: -1], provenance: .estimated)
        #expect(SpokenFeedback.phrase(for: s, settings: settings([.peakWristSpeed, .hipToWristLag]))
            == "Peak wrist speed about eight point three meters per second. Hips trailed the wrist by one millisecond.")
    }

    @Test func warnsOnlyAgainstUserTargets() {
        let targets = SwingTargets(tempoRatio: 3, tempoTolerance: 0.3, backswingDuration: 0.8, hipTurnDegrees: 45)
        #expect(SpokenFeedback.warnings(for: swing([.tempoRatio: 3.2, .headPeakRotationAtImpact: 80]), targets: targets).isEmpty)
        #expect(SpokenFeedback.warnings(for: swing([.tempoRatio: 2.2, .hipTurnBackswing: -30]), targets: targets)
            == ["Tempo below your target of three to one", "Hip turn under your target of forty-five degrees"])
        #expect(SpokenFeedback.warnings(for: swing([.tempoRatio: 2.2], confidence: 0.1), targets: targets).isEmpty)
    }
}

@Suite struct MetronomeTests {
    private func schedule(ratio: Double = 3, swing: Double = 1.2, rest: Double = 2) -> MetronomeSchedule {
        var s = MetronomeSettings()
        s.ratio = ratio; s.swingDuration = swing; s.restDuration = rest
        return MetronomeSchedule(s, sampleRate: 48_000)
    }

    @Test func beatsFollowRatio() {
        let s = schedule()
        #expect(s.topFrame == 43_200 && s.impactFrame == 57_600 && s.cycleFrames == 153_600)
        #expect(s.topFrame == 3 * (s.impactFrame - s.topFrame))
    }

    @Test func findsCurrentAndNextBeat() {
        let s = schedule()
        #expect(s.beat(at: -1) == nil)
        #expect(s.next(after: -1).frame == 0)
        #expect(s.beat(at: 0) == .takeaway)
        #expect(s.beat(at: 43_199) == .takeaway && s.beat(at: 43_200) == .top)
        #expect(s.beat(at: 153_599) == .impact && s.beat(at: 153_600) == .takeaway)
        #expect(s.next(after: 0).frame == 43_200)
        #expect(s.next(after: 43_200).beat == .impact)
        #expect(s.next(after: 153_600 + 57_600).frame == 2 * 153_600)
    }

    @Test func clampsUnusableSettings() {
        let s = schedule(ratio: .nan, swing: 0, rest: -4)
        #expect(0 < s.topFrame && s.topFrame < s.impactFrame && s.impactFrame < s.cycleFrames)
        #expect(Double(s.cycleFrames - s.impactFrame) >= MetronomeSchedule.toneDuration * 48_000 - 1)
    }

    @Test func tonesStartExactlyOnTheBeat() {
        let s = schedule()
        let audio = s.renderCycle()
        #expect(audio.count == s.cycleFrames)
        for beat in [s.takeawayFrame, s.topFrame, s.impactFrame] {
            if beat > 0 { #expect(audio[(beat - 100)..<beat].allSatisfy { $0 == 0 }) }
            #expect(audio[beat..<(beat + 480)].contains { abs($0) > 0.2 })
        }
        #expect(audio.allSatisfy { abs($0) <= 1 })
    }

    @Test func chimeFileOpensWithTheRightLength() throws {
        let samples = ToneSynth.render(ToneSynth.chime, duration: ToneSynth.chimeDuration, sampleRate: 44_100)
        let player = try AVAudioPlayer(data: ToneSynth.wav(samples, sampleRate: 44_100))
        #expect(abs(player.duration - ToneSynth.chimeDuration) < 0.001 && player.numberOfChannels == 1)
    }

    @Test func chimeIsAudibleAndDoesNotClip() {
        let chime = ToneSynth.render(ToneSynth.chime, duration: ToneSynth.chimeDuration, sampleRate: 44_100)
        #expect(chime.count == 24_255)
        #expect(chime.contains { abs($0) > 0.2 } && chime.allSatisfy { abs($0) < 1 })
        #expect(abs(chime.first!) < 0.01 && abs(chime.last!) < 0.01)
    }
}
