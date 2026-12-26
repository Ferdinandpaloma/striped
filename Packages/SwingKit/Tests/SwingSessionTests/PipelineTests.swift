import Foundation
import Testing
import SwingAnalytics
import SwingCore
import SwingSimulation
import SwingStore
@testable import SwingSession

@Suite struct PipelineTests {
    private let id = UUID()

    private func pipeline(club: Club = .iron) -> SwingPipeline {
        SwingPipeline(sessionID: id, analyzer: FakeAnalyzer(), context: AnalysisContext(club: club, settings: UserSettings()),
                      anchorDate: Date(timeIntervalSince1970: 0))
    }

    private func batch(_ source: SensorSource, _ range: Range<Double>, _ impacts: [Double] = []) -> MotionBatch {
        FakeSource.batch(source, range, impacts: impacts, session: id)
    }

    @Test func waitsForSlowSensorsThenGivesUp() async {
        let patient = pipeline()
        _ = await patient.ingest(batch(.headphones, 0..<3))
        #expect(await patient.ingest(batch(.watch, 0..<6.5, [5])).isEmpty)
        let swings = await patient.ingest(batch(.headphones, 3..<6.5))
        #expect(swings.first?.quality.map(\.source) == [.watch, .headphones])
        #expect(swings.first?.date == Date(timeIntervalSince1970: 5))

        let impatient = pipeline()
        _ = await impatient.ingest(batch(.headphones, 0..<4))
        #expect(await impatient.ingest(batch(.watch, 0..<8, [5])).count == 1)
    }

    @Test func closeDetectionsAreOneSwing() async {
        let p = pipeline()
        #expect(await p.ingest(batch(.watch, 0..<12, [5, 6, 9])).map(\.timeline.impact) == [5, 9])
    }

    @Test func headphonesNeverDetect() async {
        let p = pipeline()
        #expect(await p.ingest(batch(.headphones, 0..<12, [5])).isEmpty)
        #expect(await p.flush().isEmpty)
    }

    @Test func swingKeepsTheClubItWasMadeWith() async {
        let p = pipeline(club: .driver)
        _ = await p.ingest(batch(.headphones, 0..<3))
        _ = await p.ingest(batch(.watch, 0..<6, [5])) // detected, waiting for headphones
        await p.setClub(.putter)
        let swings = await p.flush()
        #expect(swings.map(\.club) == [.driver])
    }

    /// The watch delivers about a second late, so the change is known before the swing made ahead of it.
    @Test func clubChangeAppliesFromItsOwnTime() async {
        let p = pipeline(club: .driver)
        await p.setClub(.putter, at: 6)
        #expect(await p.ingest(batch(.watch, 0..<18, [5, 15])).map(\.club) == [.driver, .putter])
    }

    @Test func clockCorrectionDoesNotSilenceTheSensor() async {
        let p = pipeline()
        #expect(await p.ingest(batch(.watch, 1_000..<1_008, [1_005])).count == 1)
        var swings: [SwingRecord] = []
        for t in 100..<120 { swings += await p.ingest(batch(.watch, Double(t)..<Double(t + 1), [110])) }
        #expect(swings.map(\.timeline.impact) == [110])
        #expect(await p.hasLateData)
        // The same data again, long after, is not another swing.
        #expect(await p.ingest(batch(.watch, 1_000..<1_008, [1_005])).isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func impossibleTimesAreSurvived() async {
        let odd = [-1e300, 0, 1, .nan, 1e18, 1e300, .infinity].map {
            MotionSample(timestamp: $0, attitude: .identity, rotationRate: .zero, userAcceleration: .zero, gravity: [0, 0, -1])
        }
        for samples in [odd, Array(odd.reversed())] {
            let found = await SwingPipeline.reanalyze(
                MotionCapture(streams: [.watch: samples, .phone: batch(.phone, 0..<9, [5]).samples]), sessionID: id, analyzer: FakeAnalyzer(),
                context: AnalysisContext(club: .iron, settings: UserSettings()), startDate: Date(), isSimulated: false)
            #expect(found.swings.count <= 1)
        }
    }
}

/// Reading a recording a minute at a time must give exactly what reading all of it gives.
@Suite struct StoredReplayTests {
    private func batch(_ source: SensorSource, _ range: Range<Double>, _ impacts: [Double] = []) -> MotionBatch {
        FakeSource.batch(source, range, impacts: impacts, session: UUID())
    }

    private func compare(_ capture: MotionCapture, club: Club = .iron, analyzer: any SwingAnalyzing,
                         clubs: [(from: TimeInterval, club: Club)] = []) async throws -> Int {
        let store = try SwingStore(inMemory: true), id = UUID(), date = Date(timeIntervalSince1970: 0)
        for batch in capture.batches(sessionID: id, interval: 0.7) { try await store.appendRaw(batch) }
        let context = AnalysisContext(club: club, settings: UserSettings())
        // Storage rounds values, so both sides start from what was stored.
        let all = try await store.rawCapture(sessionID: id)
        let whole = await SwingPipeline.reanalyze(all, sessionID: id, analyzer: analyzer, context: context,
                                                  startDate: date, isSimulated: true, clubs: clubs)
        let pieces = try await SwingPipeline.reanalyze(sessionID: id, in: store, analyzer: analyzer, context: context,
                                                       startDate: date, isSimulated: true, clubs: clubs)
        #expect(pieces.swings.map(\.timeline) == whole.swings.map(\.timeline))
        #expect(pieces.swings.map(\.metrics) == whole.swings.map(\.metrics))
        #expect(pieces.swings.map(\.quality) == whole.swings.map(\.quality))
        #expect(pieces.swings.map(\.path) == whole.swings.map(\.path))
        #expect(pieces.swings.map(\.hipTurn) == whole.swings.map(\.hipTurn))
        #expect(pieces.swings.map(\.club) == whole.swings.map(\.club))
        #expect(pieces.swings.map(\.date) == whole.swings.map(\.date))
        // Every event has its own identifier.
        func plain(_ events: [DetectionEvent]) -> [DetectionEvent] { events.map { var event = $0; event.id = id; return event } }
        #expect(plain(pieces.events) == plain(whole.events))
        #expect(pieces.sources == Set(all.streams.keys))
        let times = all.streams.values.joined().map(\.timestamp)
        #expect(pieces.times == times.min()!...times.max()!)
        return pieces.swings.count
    }

    @Test(arguments: [3, 4, 5] as [UInt64]) func realAnalyzer(seed: UInt64) async throws {
        let recording = SimulatedSession.range(club: .iron, swings: 14, rig: SensorRig(seed: seed)).generate()
        let middle = recording.swings[7].timeline.address - 1
        let count = try await compare(recording.capture.applying([.droppedSamples(.watch, fraction: 0.03)]), analyzer: SwingAnalyzer(),
                                      clubs: [(-.infinity, .iron), (middle, .wedge)])
        #expect(count >= 12)
    }

    @Test func swingAcrossTheCutAndLongSilence() async throws {
        // Impacts right at the one-minute cut, and an hour without data.
        let samples = batch(.watch, 0..<130, [59.9, 120.1]).samples + batch(.watch, 3_700..<3_720, [3_710]).samples
        let count = try await compare(MotionCapture(streams: [.watch: samples, .phone: batch(.phone, 5..<125, []).samples]), analyzer: FakeAnalyzer())
        #expect(count == 3)
    }

    @Test(.timeLimit(.minutes(1))) func impossibleTimesAreSurvived() async throws {
        let store = try SwingStore(inMemory: true), id = UUID()
        let odd = [-1e300, 0, 1, .nan, 1e18, 1e300, .infinity].map {
            MotionSample(timestamp: $0, attitude: .identity, rotationRate: .zero, userAcceleration: .zero, gravity: [0, 0, -1])
        }
        try await store.appendRaw(MotionBatch(sessionID: id, source: .watch, sequence: 0, samples: odd))
        let found = try await SwingPipeline.reanalyze(sessionID: id, in: store, analyzer: FakeAnalyzer(),
                                                      context: AnalysisContext(club: .iron, settings: UserSettings()), startDate: Date(), isSimulated: false)
        #expect(found.swings.isEmpty && found.sources == [.watch])
    }
}

@Suite struct SimulatedPracticeTests {
    /// True once SwingAnalytics has its real detector.
    static let hasRealAnalyzer = !String(describing: type(of: SwingAnalyzer().makeDetector(source: .watch, club: .iron, settings: .init())))
        .contains("Stub")

    /// The real source implementations at 20 times normal speed.
    @MainActor private func practice(_ analyzer: any SwingAnalyzing, club: Club, seconds: Double) async throws -> SessionRecord {
        let begin = ProcessInfo.processInfo.systemUptime
        let sources = SimulatedSensors.makeSources(seed: 5) { begin + (ProcessInfo.processInfo.systemUptime - begin) * 20 }
        let controller = PracticeController(store: try SwingStore(inMemory: true), analyzer: analyzer, coach: CoachingEngine(),
                                            feedback: nil, sources: [], simulatedSources: sources)
        controller.setSimulated(true)
        await controller.start(club: club)
        try await Task.sleep(for: .seconds(seconds / 20))
        // On a busy Mac a stall skips simulated time, as it would for a real sensor; give it another swing.
        for _ in 0..<100 where controller.swings.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        return try #require(await controller.stop())
    }

    @Test func demoSessionRunsEndToEnd() async throws {
        let session = try await practice(FakeAnalyzer(), club: .driver, seconds: 24)
        #expect(session.isSimulated && !session.swings.isEmpty && session.swings.allSatisfy { $0.isSimulated })
        #expect(Set(session.sources) == [.watch, .headphones, .phone])
    }

    @Test(.enabled(if: hasRealAnalyzer)) func demoSessionWithTheRealAnalyzer() async throws {
        let session = try await practice(SwingAnalyzer(), club: .driver, seconds: 24)
        #expect(!session.swings.isEmpty)
        #expect(session.swings.allSatisfy { ($0.value(.tempoRatio) ?? 0) > 2 && ($0.value(.tempoRatio) ?? 9) < 4.5 })
    }

    @Test(.enabled(if: hasRealAnalyzer), arguments: [Handedness.right, .left], [Club.driver, .wedge])
    func realAnalyzerFindsScriptedSwings(hand: Handedness, club: Club) async {
        let recording = SimulatedSession.range(club: club, swings: 6, rig: SensorRig(hand: hand, seed: 11)).generate()
        var settings = UserSettings()
        settings.handedness = hand
        settings.watchWrist = hand.leadWrist
        let swings = await SwingPipeline.reanalyze(
            recording.capture.applying([.droppedSamples(.watch, fraction: 0.02)]), sessionID: UUID(), analyzer: SwingAnalyzer(),
            context: AnalysisContext(club: club, settings: settings), startDate: Date(), isSimulated: true).swings
        #expect(swings.count == recording.swings.count)
        for (found, truth) in zip(swings, recording.swings) { #expect(abs(found.timeline.impact - truth.timeline.impact) < 0.1) }
    }
}
