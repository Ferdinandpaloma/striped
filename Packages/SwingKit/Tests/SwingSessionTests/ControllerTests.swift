import Foundation
import Testing
import SwingCore
import SwingStore
@testable import SwingSession

@MainActor @Suite struct LifecycleTests {
    @Test func recordsAnalyzesAndStoresASession() async throws {
        let rig = try Rig(), controller = rig.controller
        await controller.bootstrap()
        await controller.start(club: .driver)
        #expect(controller.state == .recording && rig.feedback.started == 1)
        for t in stride(from: 0.0, to: 8, by: 1) {
            for source in [rig.headphones, rig.watch, rig.phone] {
                source.emit(t..<(t + 1), impacts: source.source == .headphones ? [] : [5])
            }
            await rig.settle()
        }
        #expect(await eventually { controller.swings.count == 1 })
        let swing = try #require(controller.latestSwing)
        #expect(swing.index == 1 && swing.club == .driver && !swing.isSimulated)
        #expect(Set(swing.quality.map(\.source)) == [.watch, .headphones, .phone])
        #expect(await eventually { rig.watch.summaries.count == 1 })
        #expect(rig.watch.summaries[0] == SwingSummary(count: 1, tempoRatio: 3, isOnTarget: true))

        let finished = try #require(await controller.stop())
        #expect(controller.state == .idle && rig.feedback.stopped == 1 && rig.feedback.swings.count == 1)
        #expect(finished.endDate != nil && finished.insights.first?.evidence == "1 swings, 0 earlier")
        #expect(Set(finished.sources) == [.watch, .headphones, .phone])
        #expect(try await rig.store.sessions() == [finished])
        #expect(try await rig.store.rawCapture(sessionID: finished.id)[.watch].count == 400)
        #expect(rig.watch.calls == ["start", "stop"])
    }

    @Test func rawRecordingCanBeTurnedOff() async throws {
        let rig = try Rig()
        rig.controller.settings.keepRawRecordings = false
        await rig.controller.start(club: .iron)
        rig.watch.emit(0..<8, impacts: [5])
        #expect(await eventually { rig.controller.swings.count == 1 })
        let id = try #require(await rig.controller.stop()).id
        #expect(try await rig.store.rawCapture(sessionID: id).streams.isEmpty)
        #expect(try await rig.store.session(id: id)?.swings.count == 1)
    }

    @Test func finalBatchFlushedByStopIsAnalyzed() async throws {
        let rig = try Rig(sources: [.watch])
        await rig.controller.start(club: .iron)
        rig.watch.emit(0..<5)
        rig.watch.onStop = { $0.emit(5..<7, impacts: [6]) }
        #expect(await rig.controller.stop()?.swings.count == 1)
    }

    @Test func pauseStopsTheClockAndResumeContinues() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        await controller.start(club: .iron)
        rig.watch.emit(0..<8, impacts: [5])
        #expect(await eventually { controller.swings.count == 1 })
        controller.uptime = { 8 }
        await controller.pause()
        #expect(controller.state == .paused)
        let elapsed = controller.elapsed()
        #expect(controller.elapsed(at: Date().addingTimeInterval(100)) == elapsed)
        rig.watch.emit(8..<20, impacts: [15]) // not recording
        await rig.settle()
        await controller.resume()
        rig.watch.emit(60..<68, impacts: [65])
        #expect(await eventually { controller.swings.count == 2 })
        let finished = try #require(await controller.stop())
        #expect(finished.swings.map(\.timeline.impact) == [5, 65] && finished.swings.map(\.index) == [1, 2])
        #expect(rig.watch.calls == ["start", "pause", "resume", "stop"])
    }

    @Test func pauseKeepsTheFinalFlush() async throws {
        let rig = try Rig(sources: [.watch])
        await rig.controller.start(club: .iron)
        rig.watch.emit(0..<5)
        await rig.settle()
        rig.watch.onPause = { $0.emit(5..<7, impacts: [6]) }
        await rig.controller.pause()
        await rig.settle()
        let id = try #require(rig.controller.session?.id)
        let recorded = try await rig.store.rawCapture(sessionID: id)[.watch].last?.timestamp ?? 0
        await rig.controller.stop()
        #expect(recorded > 6.9)
    }

    @Test func startFailureReturnsToIdle() async throws {
        let rig = try Rig()
        for source in [rig.watch, rig.headphones, rig.phone] { source.startError = .sensorUnavailable(source.source) }
        await rig.controller.start(club: .iron)
        #expect(rig.controller.state == .idle && rig.controller.session == nil)
        #expect(rig.controller.errorMessage?.contains("Apple Watch motion is not available.") == true)
        #expect(try await rig.store.sessions().isEmpty)
        // A later attempt with one working sensor succeeds.
        rig.phone.startError = nil
        await rig.controller.start(club: .iron)
        rig.phone.emit(0..<8, impacts: [5])
        #expect(await eventually { rig.controller.swings.count == 1 })
        await rig.controller.stop()
        #expect(rig.watch.calls == ["start", "start"])
    }

    @Test func forgottenRecordingStopsItself() async throws {
        let rig = try Rig(sources: [.watch])
        rig.controller.autoStopInterval = 0.1
        await rig.controller.start(club: .iron)
        #expect(await eventually { rig.controller.state == .idle })
        #expect(rig.controller.session?.endDate != nil)
    }

    @Test func interruptedSessionKeepsSensorsAndDuration() async throws {
        let rig = try Rig(sources: [.watch, .phone])
        await rig.controller.start(club: .iron)
        rig.watch.emit(0..<3) // no swing yet
        let id = try #require(rig.controller.session?.id)
        var stored: SessionRecord?
        for _ in 0..<60 {
            stored = try await rig.store.session(id: id)
            if stored?.sources.isEmpty == false { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(stored?.sources == [.watch] && stored?.endDate == nil)
        let duration = try #require(stored?.activeDuration)
        #expect(duration > 1)
        // The process dies here; the next launch closes the session.
        let relaunched = try Rig(store: rig.store)
        await relaunched.controller.bootstrap()
        let closed = try #require(try await rig.store.session(id: id))
        #expect(closed.sources == [.watch] && closed.endDate == closed.startDate.addingTimeInterval(closed.activeDuration))
        await rig.controller.stop()
    }

    @Test func goalLabelsFlagsAndDiagnosticsFollowTheSession() async throws {
        let rig = try Rig(sources: [.watch])
        await rig.controller.bootstrap()
        await rig.controller.setGoal(.tempoOnTarget)
        await rig.controller.start(club: .iron)
        rig.watch.emit(0..<8, impacts: [5])
        #expect(await eventually { rig.controller.swings.count == 1 })
        #expect(rig.controller.goalProgress?.hits == 1)
        let stream = try #require(rig.controller.diagnostics[.watch])
        #expect(stream.sampleCount > 0 && stream.missingSamples == 0 && stream.outOfOrderSamples == 0)
        await rig.controller.setLabel(" 7 iron ", swing: rig.controller.swings[0])
        let sent = rig.watch.summaries.count
        await rig.controller.flagMissedSwing()
        rig.watch.remote.send(.missedSwing(rig.controller.session!.id, at: 6.5))
        rig.watch.remote.send(.missedSwing(UUID(), at: 7))
        #expect(await eventually { rig.controller.session?.events?.contains { $0.kind == .flaggedMissed && $0.time == 6.5 } == true })
        #expect(rig.controller.session?.events?.count { $0.kind == .flaggedMissed } == 2)
        // The summary follows the stored event.
        #expect(await eventually { rig.watch.summaries.count == sent + 2 })
        #expect(rig.watch.summaries.last?.count == 1)
        await rig.controller.stop()
        let record = try #require(rig.controller.session)
        #expect(record.swings[0].label == "7 iron")
        #expect(record.events?.map(\.kind).contains(.flaggedMissed) == true)
        #expect(record.events?.contains { $0.kind == .detected } == true)
        await rig.controller.deleteSwing(record.swings[0])
        #expect(rig.controller.session?.events?.last?.kind == .flaggedFalse)
        #expect(rig.controller.goalProgress?.hits == 0)
        await rig.controller.setGoal(nil)
        #expect(rig.controller.goalProgress == nil)
    }

    @Test func clubChangeReachesTheWatch() async throws {
        let rig = try Rig(sources: [.watch])
        await rig.controller.start(club: .iron)
        await rig.controller.changeClub(.putter)
        #expect(rig.watch.calls == ["start", "club putter"])
        await rig.controller.stop()
    }

    @Test func bootstrapClosesInterruptedSessionsAndLoadsState() async throws {
        let store = try SwingStore(inMemory: true), id = UUID(), start = Date(timeIntervalSince1970: 1_000)
        let line = FakeDetectorTimeline.at(5)
        let swing = SwingRecord(sessionID: id, index: 1, date: start.addingTimeInterval(60), club: .iron, timeline: line,
                                metrics: [], quality: [], confidence: 1)
        try await store.save(SessionRecord(id: id, startDate: start, club: .iron, swings: [swing]))
        try await store.save(SessionRecord(startDate: start, club: .iron))
        var settings = UserSettings()
        settings.handedness = .left
        try await store.saveSettings(settings)

        let rig = try Rig(store: store)
        await rig.controller.bootstrap()
        #expect(rig.controller.settings.handedness == .left && rig.controller.state == .idle)
        #expect(try await store.session(id: id)?.endDate == swing.date)
        #expect(try await store.sessions().allSatisfy { $0.endDate != nil })
        #expect(await eventually { rig.controller.devices.count == 3 })
        rig.controller.settings.watchWrist = .right
        rig.controller.settings.detectionSensitivity = 0.9
        await rig.settle()
        #expect(try await store.loadSettings() == rig.controller.settings)
    }
}

enum FakeDetectorTimeline {
    static func at(_ impact: Double) -> SwingTimeline {
        SwingTimeline(address: impact - 2, takeaway: impact - 1, backswing: impact - 0.9, top: impact - 0.25, transition: impact - 0.25,
                      downswing: impact - 0.2, impact: impact, followThrough: impact + 0.02, finish: impact + 0.5)
    }
}

@MainActor @Suite struct DeviceTests {
    @Test func phoneTakesOverWhileTheWatchIsGone() async throws {
        let rig = try Rig(sources: [.watch, .phone]), controller = rig.controller
        await controller.bootstrap()
        await controller.start(club: .iron)
        for t in stride(from: 0.0, to: 40, by: 1) {
            let impacts = [5.5, 20.5, 35.5]
            if !(10..<30).contains(t) { rig.watch.emit(t..<(t + 1), impacts: impacts) }
            rig.phone.emit(t..<(t + 1), impacts: impacts)
            if t == 10 { rig.watch.statuses.send(DeviceStatus(source: .watch, state: .reconnecting)) }
            await rig.settle()
        }
        #expect(await eventually { controller.devices[.watch]?.state == .reconnecting && controller.swings.count == 3 })
        let finished = try #require(await controller.stop())
        #expect(finished.swings.map(\.timeline.impact) == [5.5, 20.5, 35.5])
        #expect(finished.swings.map { $0.metrics[0].sources } == [[.watch], [.phone], [.watch]])
    }

    /// The watch reconnects and delivers a backlog in order while headphones kept streaming.
    @Test func backlogAfterReconnectIsNotLost() async throws {
        let rig = try Rig(sources: [.watch, .headphones])
        await rig.controller.start(club: .iron)
        rig.watch.emit(0..<2)
        rig.headphones.emit(0..<20)
        await rig.settle()
        for t in stride(from: 2.0, to: 20, by: 1) { rig.watch.emit(t..<(t + 1), impacts: [6.5]) }
        await rig.settle()
        let finished = try #require(await rig.controller.stop())
        #expect(finished.swings.count == 1)
    }

    @Test func outOfOrderBatchesAreRecoveredWhenStopping() async throws {
        let rig = try Rig(sources: [.watch])
        await rig.controller.start(club: .iron)
        rig.watch.emit(0..<4)
        rig.watch.emit(6..<9)
        rig.watch.emit(4..<6, impacts: [5]) // late
        await rig.settle()
        #expect(rig.controller.swings.isEmpty)
        let finished = try #require(await rig.controller.stop())
        #expect(finished.swings.map(\.timeline.impact) == [5])
        #expect(try await rig.store.session(id: finished.id)?.swings.count == 1)
    }

    @Test func duplicatedBatchesDoNotDuplicateSwings() async throws {
        let rig = try Rig(sources: [.watch, .phone])
        await rig.controller.start(club: .iron)
        for _ in 0..<2 {
            rig.watch.emit(0..<9, impacts: [5])
            rig.phone.emit(0..<9, impacts: [5.02])
        }
        #expect(await eventually { rig.controller.swings.count == 1 })
        let finished = try #require(await rig.controller.stop())
        #expect(finished.swings.count == 1 && rig.feedback.swings.count == 1)
    }

    @Test func batchesOfAnotherSessionAreIgnored() async throws {
        let rig = try Rig(sources: [.watch])
        await rig.controller.start(club: .iron)
        rig.watch.emit(0..<9, impacts: [5], session: UUID())
        await rig.settle()
        #expect(await rig.controller.stop()?.sources.isEmpty == true)
    }

    @Test func calibrationIsStoredAndFailuresAreReported() async throws {
        let rig = try Rig(), controller = rig.controller
        rig.phone.onStart = { $0.emit(0..<3) }
        #expect(await controller.calibrate(.phone)?.source == .phone)
        #expect(controller.state == .idle && controller.calibrations[.phone] != nil)
        #expect(try await rig.store.loadCalibrations()[.phone] != nil)
        #expect(rig.phone.calls == ["prepare", "start", "stop"])
        rig.watch.startError = .permissionDenied("Allow motion access.")
        #expect(await controller.calibrate(.watch) == nil)
        #expect(controller.errorMessage == "Allow motion access." && controller.state == .idle)
    }
}

@MainActor @Suite struct RemoteTests {
    private func config(_ club: Club = .wedge) -> WatchSessionConfig {
        WatchSessionConfig(sessionID: UUID(), startDate: Date(timeIntervalSinceNow: -7_200), club: club, settings: UserSettings())
    }

    @Test func watchControlsTheSession() async throws {
        let rig = try Rig(), controller = rig.controller, config = config()
        await controller.bootstrap()
        await rig.settle()
        rig.watch.remote.send(.start(config))
        #expect(await eventually { controller.state == .recording })
        #expect(controller.session?.id == config.sessionID && controller.session?.club == .wedge)
        rig.watch.remote.send(.pause(UUID())) // another session
        rig.watch.remote.send(.pause(config.sessionID))
        #expect(await eventually { controller.state == .paused })
        rig.watch.remote.send(.resume(config.sessionID))
        #expect(await eventually { controller.state == .recording })
        rig.watch.remote.send(.stop(config.sessionID))
        #expect(await eventually { controller.state == .idle })
        #expect(controller.session?.endDate != nil)
    }

    @Test func offlineRecordingIsImported() async throws {
        let rig = try Rig(), config = config()
        let batches = [FakeSource.batch(.watch, 0..<10, impacts: [5], session: config.sessionID),
                       FakeSource.batch(.watch, 10..<20, impacts: [15], session: config.sessionID, sequence: 1)]
        await rig.controller.bootstrap()
        await rig.settle()
        let confirmed = Broadcaster<Bool>(replaysLatest: true)
        rig.watch.remote.send(.imported(config, batches, stored: { confirmed.send($0) }))
        #expect(await eventually { confirmed.current == true })
        #expect(await eventually { rig.controller.storeRevision >= 2 })
        await rig.settle()
        let record = try #require(try await rig.store.session(id: config.sessionID))
        #expect(record.swings.count == 2 && record.club == .wedge && record.sources == [.watch])
        #expect(abs(record.activeDuration - 19.98) < 0.01)
        #expect(rig.controller.state == .idle && rig.controller.session == nil)
        let end = try #require(record.endDate)
        #expect(end.timeIntervalSince(record.startDate) < 60)
        // Delivered twice.
        await rig.controller.importBatches(batches, config: config)
        #expect(try await rig.store.session(id: config.sessionID)?.swings.map(\.id) == record.swings.map(\.id))
    }

    @Test func importedSimulatedDataStaysLabelled() async throws {
        let rig = try Rig(), config = config()
        await rig.controller.importBatches([FakeSource.batch(.watch, 0..<10, impacts: [5], session: config.sessionID, isSimulated: true)],
                                           config: config)
        let record = try #require(try await rig.store.session(id: config.sessionID))
        #expect(record.swings.count == 1)
        #expect(record.isSimulated && record.swings.allSatisfy { $0.isSimulated })
    }

    @Test func dataImportedDuringTheSessionIsUsedWhenItStops() async throws {
        let rig = try Rig(sources: [.watch, .headphones])
        await rig.controller.start(club: .iron)
        rig.headphones.emit(0..<12)
        await rig.settle()
        let session = try #require(rig.controller.session)
        await rig.controller.importBatches([FakeSource.batch(.watch, 0..<12, impacts: [5], session: session.id)],
                                           config: WatchSessionConfig(sessionID: session.id, startDate: session.startDate, club: .iron, settings: UserSettings()))
        #expect(rig.controller.swings.isEmpty)
        #expect(await rig.controller.stop()?.swings.count == 1)
    }
}

@MainActor @Suite struct EditingTests {
    private func recorded(_ rig: Rig, impacts: [Double]) async throws -> SessionRecord {
        await rig.controller.start(club: .iron)
        rig.watch.emit(0..<(impacts.last! + 4), impacts: impacts)
        #expect(await eventually { rig.controller.swings.count == impacts.count })
        return try #require(await rig.controller.stop())
    }

    @Test func reanalysisKeepsGolferEdits() async throws {
        let rig = try Rig(sources: [.watch])
        let session = try await recorded(rig, impacts: [5, 15])
        await rig.controller.setPracticeSwing(true, swing: session.swings[1])
        await rig.controller.setStartLine(.left, swing: session.swings[0])
        try await rig.store.appendRaw(FakeSource.batch(.watch, 19..<30, impacts: [25], session: session.id, sequence: 9))
        await rig.controller.reanalyze(sessionID: session.id)
        let result = try #require(try await rig.store.session(id: session.id))
        #expect(result.swings.map(\.isPracticeSwing) == [false, true, false])
        #expect(result.swings.map(\.startLine) == [.left, nil, nil])
        #expect(result.swings.prefix(2).map(\.id) == session.swings.map(\.id))
        #expect(rig.controller.session == result)
    }

    @Test func deletedSwingStaysDeletedAfterReanalysis() async throws {
        let rig = try Rig(sources: [.watch])
        let session = try await recorded(rig, impacts: [5, 15, 25])
        await rig.controller.deleteSwing(session.swings[1])
        #expect(rig.controller.swings.map(\.index) == [1, 2])
        #expect(rig.controller.session?.insights.first?.evidence == "2 swings, 0 earlier")
        await rig.controller.reanalyze(sessionID: session.id)
        #expect(rig.controller.swings.map(\.timeline.impact) == [5, 25])
    }

    @Test func numberingContinuesAfterDeletingDuringPractice() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        await controller.start(club: .iron)
        rig.watch.emit(0..<19, impacts: [5, 15])
        #expect(await eventually { controller.swings.count == 2 })
        await controller.deleteSwing(controller.swings[0])
        rig.watch.emit(19..<29, impacts: [25])
        #expect(await eventually { controller.swings.count == 2 })
        let indices = controller.swings.map(\.index)
        await controller.stop()
        #expect(indices == [1, 2])
    }

    @Test func sessionsCanBeDeletedButNotWhileRecording() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        await controller.start(club: .iron)
        let id = try #require(controller.session?.id)
        await controller.deleteSession(id: id)
        #expect(try await rig.store.session(id: id) != nil)
        await controller.stop()
        await controller.deleteSession(id: id)
        #expect(controller.session == nil)
        #expect(try await rig.store.sessions().isEmpty)
        await controller.deleteAllData()
        #expect(controller.settings == UserSettings())
    }
}
