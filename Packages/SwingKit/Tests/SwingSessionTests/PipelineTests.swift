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
        withKnownIssue("Pending swings are recorded with the club selected after them") { #expect(swings.map(\.club) == [.driver]) }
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
            context: AnalysisContext(club: club, settings: settings), startDate: Date(), isSimulated: true)
        #expect(swings.count == recording.swings.count)
        for (found, truth) in zip(swings, recording.swings) { #expect(abs(found.timeline.impact - truth.timeline.impact) < 0.1) }
    }
}
