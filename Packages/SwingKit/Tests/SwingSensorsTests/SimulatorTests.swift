#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwingCore
import Testing
@testable import SwingAudio
@testable import SwingSensors

/// Runs the platform code paths that need no hardware. Not part of `swift test` on macOS.
@Suite(.serialized) @MainActor struct SimulatorTests {
    @Test func sourcesReportHonestStatusAndRefuseToStart() async throws {
        let sources = HardwareSensors.makeSources()
        #expect(Set(sources.map(\.source)) == Set(SensorSource.allCases))
        try await Task.sleep(for: .seconds(1))
        let config = WatchSessionConfig(sessionID: UUID(), startDate: Date(), club: .iron, settings: UserSettings())
        for source in sources {
            var iterator = source.statusUpdates().makeAsyncIterator()
            let status = try #require(await iterator.next())
            #expect(!status.state.isUsable && !status.isSimulated, "\(status)")
            #expect(status.detail != nil)
            await #expect(throws: (any Error).self) { try await source.start(config) }
            await source.pause()
            await source.resume()
            await source.stop()
        }
    }

    @Test func metronomeBeatsInOrder() async throws {
        let metronome = Metronome()
        var settings = MetronomeSettings()
        settings.swingDuration = 0.8
        settings.restDuration = 0.4
        metronome.start(settings, volume: 0.01)
        var beats: [Metronome.Beat] = []
        for _ in 0..<600 where beats.count < 5 {
            if let beat = metronome.lastBeat, beat != beats.last { beats.append(beat) }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(beats == [.takeaway, .top, .impact, .takeaway, .top])
        metronome.stop()
        #expect(!metronome.isRunning && metronome.lastBeat == nil)
    }

    @Test func diagnosticsHaveUniqueLabelsWithoutHardware() async {
        for source in HardwareSensors.makeSources() {
            let items = await source.diagnostics()
            #expect(!items.isEmpty && Set(items.map(\.id)).count == items.count, "\(source.source): \(items)")
        }
    }

    @Test func countdownCuesPlay() async throws {
        let cues = CountdownCues()
        for cue in [CountdownCues.Cue.tick, .tick, .start] {
            cues.play(cue, volume: 0.01)
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    @Test func stoppingAListenerThatNeverStartedIsSafe() {
        let listener = ShotLabelListener()
        listener.stop()
        listener.stop()
    }

    @Test func feedbackSurvivesRapidSwings() async throws {
        let engine = FeedbackEngine()
        var settings = UserSettings()
        settings.audio.volume = 0.01
        engine.sessionStarted(settings: settings)
        let timeline = SwingTimeline(address: 0, takeaway: 1, backswing: 1.1, top: 1.8, transition: 1.81, downswing: 1.85,
                                     impact: 2.07, followThrough: 2.1, finish: 2.6)
        for i in 1...3 {
            engine.swingCompleted(SwingRecord(
                sessionID: UUID(), index: i, date: Date(), club: .iron, timeline: timeline,
                metrics: [Metric(kind: .tempoRatio, value: 2.9, provenance: .calculated, confidence: 1, sources: [.watch])],
                quality: [], confidence: 1), settings: settings)
            try await Task.sleep(for: .milliseconds(300))
        }
        try await Task.sleep(for: .seconds(4))
        engine.sessionStopped()
    }
}
#endif
