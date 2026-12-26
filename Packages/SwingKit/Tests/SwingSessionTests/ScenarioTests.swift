import Foundation
import Testing
import SwingAnalytics
import SwingCore
import SwingSimulation
import SwingStore
@testable import SwingSession

/// Scripted recordings with the real analyzer. They show that the parts work together on a simplified golfer;
/// they say nothing about accuracy on real swings.
@Suite struct ScenarioTests {
    private func session(_ shapes: [SwingShape], rig: SensorRig, distractors: [Distractor] = []) -> SimulatedRecording {
        var elements: [SessionElement] = [.still(2)]
        for (i, shape) in shapes.enumerated() {
            elements += [.swing(shape), .still(0.5)]
            if !distractors.isEmpty { elements += [.distractor(distractors[i % distractors.count]), .still(0.5)] }
        }
        return SimulatedSession(rig: rig, elements: elements).generate()
    }

    private func analyze(_ capture: MotionCapture, club: Club, hand: Handedness = .right,
                         calibrations: [SensorSource: SensorCalibration] = [:]) async -> [SwingRecord] {
        var settings = UserSettings()
        settings.handedness = hand
        settings.watchWrist = hand.leadWrist
        return await SwingPipeline.reanalyze(
            capture, sessionID: UUID(), analyzer: SwingAnalyzer(),
            context: AnalysisContext(club: club, settings: settings, calibrations: calibrations), startDate: Date(), isSimulated: true).swings
    }

    private func expectMatch(_ found: [SwingRecord], _ truth: [GroundTruthSwing], within tolerance: Double = 0.1, _ name: String = "",
                             sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(found.count == truth.count, "\(name)", sourceLocation: sourceLocation)
        for (a, b) in zip(found, truth) {
            #expect(abs(a.timeline.impact - b.timeline.impact) < tolerance, "\(name)", sourceLocation: sourceLocation)
        }
        #expect(found.allSatisfy { $0.metrics.allSatisfy(\.value.isFinite) }, "\(name)", sourceLocation: sourceLocation)
    }

    @Test func speedsLengthsAndTempos() async {
        let base = SwingShape(club: .iron)
        let shapes = [base.speed(1.3), base.speed(0.75), base.partial(0.75), base.practice, base.tempo(2), base.tempo(4), base.tempo(5, duration: 1.3)]
        let recording = session(shapes, rig: SensorRig(sources: [.watch], seed: 4))
        let found = await analyze(recording.capture, club: .iron)
        expectMatch(found, recording.swings)
        for (a, b) in zip(found, recording.swings) {
            #expect(abs((a.value(.tempoRatio) ?? 0) / b.timeline.tempoRatio! - 1) < 0.15)
        }
    }

    @Test(arguments: Club.allCases, Handedness.allCases)
    func everyClubAndHand(club: Club, hand: Handedness) async {
        let recording = session([SwingShape(club: club)], rig: SensorRig(hand: hand, sources: [.watch], seed: 4))
        expectMatch(await analyze(recording.capture, club: club, hand: hand), recording.swings)
    }

    @Test(arguments: [Club.driver, .pitch, .chip, .putter])
    func movementBetweenShotsIsNotCounted(club: Club) async {
        let recording = SimulatedSession(rig: SensorRig(sources: [.watch], seed: 4), elements: [.still(2)]
            + Distractor.allCases.flatMap { [.distractor($0), .still(1)] } + [.swing(SwingShape(club: club)), .still(1)]).generate()
        expectMatch(await analyze(recording.capture, club: club), recording.swings)
    }

    @Test(arguments: Array(zip(SensorRig.phoneOrientations, [PhonePlacement.leadFrontPocket, .trailFrontPocket, .waistband, .trailFrontPocket, .leadFrontPocket])))
    func phoneAloneInAnyPocket(orientation: Quaternion, placement: PhonePlacement) async {
        var rig = SensorRig(sources: [.phone], seed: 4)
        rig.phonePlacement = placement
        rig.phoneMount = rig.phoneMount * orientation
        let recording = session([SwingShape(club: .iron), SwingShape(club: .driver)], rig: rig, distractors: [.walking])
        expectMatch(await analyze(recording.capture, club: .iron), recording.swings, within: 0.15)
    }

    @Test func badTransportAndClocks() async {
        let shape = SwingShape(club: .iron)
        let recording = session([shape, shape, shape], rig: SensorRig(sources: [.watch, .phone], seed: 4), distractors: [.waggle, .clubTwirl])
        let second = recording.swings[1].timeline
        let faults: [(String, Degradation)] = [
            ("lost samples", .droppedSamples(.watch, fraction: 0.1)), ("repeats", .duplicatedSamples(.watch, fraction: 0.2)),
            ("jitter", .timestampJitter(.watch, 0.003)), ("drift", .clockError(.watch, offset: 0.03, driftPPM: 100)),
            ("outage", .disconnection(.watch, (second.address - 5)...(second.finish + 2)))]
        for (name, fault) in faults {
            expectMatch(await analyze(recording.capture.applying([fault]), club: .iron), recording.swings, within: 0.15, name)
        }
        // A step between swings moves the later ones and must not cost any.
        for step in [-1.0, 3, 90] {
            let found = await analyze(recording.capture.applying([.clockStep(.watch, at: second.address - 0.5, by: step)]).clippedToWatch, club: .iron)
            #expect(found.count == 3, "clock step \(step)")
        }
    }

    /// The phone was calibrated, then slipped round in the pocket.
    @Test func outdatedCalibrationDoesNotCostSwings() async throws {
        var rig = SensorRig(sources: [.watch, .phone], seed: 4)
        let still = SimulatedSession(rig: rig, elements: [.still(2.5)]).generate().capture
        let calibration = try SwingAnalyzer().calibrate(source: .phone, samples: still[.phone])
        rig.phoneMount = rig.phoneMount * SensorRig.phoneOrientations[4]
        let recording = session([SwingShape(club: .iron), SwingShape(club: .iron)], rig: rig)
        expectMatch(await analyze(recording.capture, club: .iron, calibrations: [.phone: calibration]), recording.swings)
    }

    // MARK: Through the controller, the store and the exports

    @MainActor @Test func recordedSessionReachesTheExports() async throws {
        struct Envelope: Decodable {
            struct Raw: Decodable { var source: SensorSource; var samples: [[Double]] }
            var sessions: [SessionRecord]
            var raw: [Raw]
        }
        let rig = try Rig(analyzer: SwingAnalyzer()), controller = rig.controller
        let shape = SwingShape(club: .driver)
        // Off the main actor, which other tests are waiting for.
        let recording = await Task.detached {
            session([shape, shape.speed(1.1), shape.tempo(3.5)], rig: SensorRig(seed: 8), distractors: [.walking, .wipingClub, .checkingWatch])
        }.value
        await controller.bootstrap()
        await controller.start(club: .driver)
        let id = try #require(controller.session?.id), second = recording.swings[1].timeline
        // The watch is out of reach for the second swing and some batches arrive twice.
        let batches = recording.capture.batches(sessionID: id).delayed(.watch, during: (second.address - 1)...(second.finish + 6))
            .scrambled(duplicates: 0.05)
        for batch in batches {
            [rig.watch, rig.headphones, rig.phone].first { $0.source == batch.source }?.output.send(batch)
        }
        let finished = try #require(await controller.stop())
        expectMatch(finished.swings, recording.swings)
        #expect(finished.isSimulated == false && Set(finished.sources) == [.watch, .headphones, .phone])
        #expect(finished.swings.allSatisfy { $0.metric(.tempoRatio)?.sources == [.watch] })
        #expect(finished.events?.filter { $0.kind == .detected }.count == 3)
        let raw = try await rig.store.rawCapture(sessionID: id)
        for source in finished.sources { #expect(raw[source].map(\.timestamp) == recording.capture[source].map(\.timestamp)) }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let json = try decoder.decode(Envelope.self, from: Data(contentsOf: await rig.store.export(sessionIDs: [id], format: .jsonWithRaw)))
        #expect(json.sessions[0].swings.map(\.timeline) == finished.swings.map(\.timeline) && json.sessions[0].events == finished.events)
        for stream in json.raw { #expect(stream.samples.map { $0[0] } == raw[stream.source].map(\.timestamp)) }
        let rows = try String(contentsOf: await rig.store.export(sessionIDs: [id], format: .csv), encoding: .utf8).split(separator: "\r\n")
        #expect(rows.count == 4)

        // On another phone the same recording gives the same swings.
        let other = try Rig(analyzer: SwingAnalyzer())
        #expect(try await other.controller.restore(from: rig.store.backup()) == 1)
        #expect(try await other.store.session(id: id) == finished)
        await other.controller.reanalyze(sessionID: id)
        #expect(try await other.store.session(id: id)?.swings.map(\.timeline) == finished.swings.map(\.timeline))
    }
}

private extension MotionCapture {
    var clippedToWatch: MotionCapture { MotionCapture(streams: streams.filter { $0.key == .watch }) }
}
