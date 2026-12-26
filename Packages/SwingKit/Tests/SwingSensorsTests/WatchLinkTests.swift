import Foundation
import SwingCore
import Testing
@testable import SwingSensors

private func config(_ id: UUID = UUID()) -> WatchSessionConfig {
    WatchSessionConfig(sessionID: id, startDate: Date(timeIntervalSince1970: 1_000_000), club: .iron, settings: UserSettings())
}

private func processor(_ c: WatchSessionConfig, phoneWall: TimeInterval = 0) -> WatchStreamProcessor {
    WatchStreamProcessor(link: WatchLinkRecord(config: c, phoneWallOffset: phoneWall))
}

private func synchronized(offset: TimeInterval) -> ClockSynchronizer {
    var c = ClockSynchronizer()
    c.addRoundTrip(sent: 1000 + offset, received: 1000.01 + offset, deviceTime: 1000.005)
    return c
}

@Suite struct WatchStreamProcessorTests {
    @Test func holdsBatchesUntilFirstPong() {
        let c = config()
        var p = processor(c)
        #expect(p.receive(batch(0, id: c.sessionID), now: 10).live.isEmpty)
        #expect(p.receive(batch(1, id: c.sessionID), now: 10.2).live.isEmpty)
        #expect(p.isWaitingForClock)
        let out = p.updateClock(synchronized(offset: 50), now: 10.4).live
        #expect(out.map(\.sequence) == [0, 1])
        #expect(abs(out[0].samples[0].timestamp - 1050) < 1e-6)
        #expect(p.clockOffset.uncertainty < 0.01)
    }

    @Test func fallsBackToWallClock() {
        let c = config()
        var p = processor(c, phoneWall: 600)
        _ = p.receive(batch(0, id: c.sessionID, wall: 700), now: 10)
        #expect(p.tick(now: 11).live.isEmpty)
        let out = p.tick(now: 12.1).live
        #expect(abs(out[0].samples[0].timestamp - 1100) < 1e-6)
        #expect(p.clockOffset.uncertainty == 0.1)
    }

    @Test func refinedOffsetKeepsOutputMonotonic() {
        let c = config()
        var p = processor(c, phoneWall: 0)
        var times: [Double] = []
        for i in 0..<40 {
            var out = p.receive(batch(i, id: c.sessionID, wall: 50.08), now: 10 + Double(i) * 0.25)
            if i == 20 { out += p.updateClock(synchronized(offset: 50), now: 15) }
            times += out.live.flatMap(\.samples).map(\.timestamp)
        }
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        #expect(abs(times.last! - (1000 + 39 * 0.25 + 0.24 + 50)) < 0.001)
    }

    @Test func dropsRepeatsAndReportsLateBatches() {
        let c = config()
        var p = processor(c)
        _ = p.updateClock(synchronized(offset: 50), now: 0)
        #expect(p.receive(batch(0, id: c.sessionID), now: 0).live.count == 1)
        let repeated = p.receive(batch(0, id: c.sessionID), now: 0.1)
        #expect(repeated.live.isEmpty && repeated.late.isEmpty)
        _ = p.receive(batch(2, id: c.sessionID), now: 0.2)
        #expect(p.tick(now: 1).live.map(\.sequence) == [2])
        let late = p.receive(batch(1, id: c.sessionID), now: 5).late
        #expect(late.map(\.sequence) == [1])
        #expect(abs(late[0].samples[0].timestamp - 1050.25) < 1e-6)
    }

    @Test func flushReleasesEverything() {
        let c = config()
        var p = processor(c)
        _ = p.receive(batch(0, id: c.sessionID), now: 0)
        _ = p.receive(batch(2, id: c.sessionID), now: 0.1)
        #expect(p.flush(now: 0.2).live.map(\.sequence) == [0, 2])
    }

    @Test func importSkipsLiveDataAndOtherSessions() throws {
        let c = config()
        var p = processor(c)
        _ = p.updateClock(synchronized(offset: 50), now: 0)
        _ = p.receive(batch(0, id: c.sessionID), now: 0)
        let imported = p.importing([batch(0, id: c.sessionID), batch(1, id: c.sessionID), batch(2)])
        #expect(imported.map(\.sequence) == [1])
        // Survives a relaunch with the same mapping.
        var restored = try JSONDecoder().decode(WatchLinkRecord.self, from: JSONEncoder().encode(p.link))
        #expect(restored.importing([batch(1, id: c.sessionID)]).isEmpty)
        #expect(abs(restored.importing([batch(3, id: c.sessionID)])[0].samples[0].timestamp - 1050.75) < 1e-6)
    }
}

@Suite struct WatchClockTests {
    @Test func clockStepWaitsForANewExchange() {
        let c = config()
        var p = processor(c)
        _ = p.updateClock(synchronized(offset: 50), now: 0)
        #expect(p.receive(batch(0, id: c.sessionID, wall: 50), now: 0).live.count == 1)
        p.clockStepped(phoneWallOffset: -5)
        #expect(p.receive(batch(1, id: c.sessionID, wall: 50), now: 1).live.isEmpty)
        let out = p.updateClock(synchronized(offset: 55), now: 1.5).live
        #expect(out.count == 1 && abs(out[0].samples[0].timestamp - 1055.25) < 1e-6)
    }

    @Test func anotherWatchContinuesTheSession() {
        let c = config()
        var p = processor(c)
        _ = p.updateClock(synchronized(offset: 50), now: 0)
        for i in 0..<8 { _ = p.receive(batch(i, id: c.sessionID), now: Double(i) * 0.25) }
        _ = p.watchChanged(phoneWallOffset: 0, now: 3)
        // The new watch booted recently and numbers from zero. It answers a ping at once.
        var clock = ClockSynchronizer()
        clock.addRoundTrip(sent: 1060, received: 1060.01, deviceTime: 20.005)
        _ = p.updateClock(clock, now: 3)
        let out = p.receive(batch(0, id: c.sessionID, start: 20), now: 3)
        #expect(out.late.isEmpty && out.live.count == 1)
        #expect(abs((out.live.first?.samples[0].timestamp ?? 0) - 1060) < 1e-6)
    }

    @Test func oldExchangesDoNotPlaceDataFromAfterTheWatchSlept() {
        // Exchange at device time 1000. The watch then slept for 500 s and recorded offline at device time 1600.
        let record = WatchLinkRecord(config: config(), clock: synchronized(offset: 50), phoneWallOffset: 0)
        #expect(abs(record.offset(at: 1600, wallClockOffset: 550).offset - 550) < 1e-6)
        // Without sleep the exchange is still the better one.
        #expect(abs(record.offset(at: 1600, wallClockOffset: 50.05).offset - 50) < 1e-6)
    }

    @Test func correctionInProgressIsReportedAsUncertainty() {
        let c = config()
        var p = processor(c)
        _ = p.updateClock(synchronized(offset: 50), now: 0)
        _ = p.receive(batch(0, id: c.sessionID), now: 0)
        _ = p.updateClock(synchronized(offset: 49), now: 0.2)
        _ = p.receive(batch(1, id: c.sessionID), now: 0.3)
        #expect(p.clockOffset.uncertainty > 0.9)
    }
}

@Suite struct WatchSessionCoordinatorTests {
    @Test func phoneStartIsRepeatedUntilConfirmed() {
        var k = WatchSessionCoordinator()
        let c = config()
        #expect(k.start(c, now: 0) == [.start(c)])
        #expect(k.reconcile(now: 1).isEmpty)
        #expect(k.reconcile(now: 3) == [.start(c)])
        #expect(k.reconcile(now: 3.5, force: true) == [.start(c)])
        k.receivedBatch(sessionID: c.sessionID)
        #expect(k.isConfirmed)
        #expect(k.reconcile(now: 100, force: true).isEmpty)
    }

    @Test func watchStartDoesNotEcho() {
        var k = WatchSessionCoordinator()
        let c = config(), id = c.sessionID
        #expect(k.receive(.start(c)) == .start(c))
        #expect(k.start(c, now: 0).isEmpty)
        #expect(k.receive(.start(c)) == nil)
        #expect(k.receive(.pause(id)) == .pause(id))
        #expect(k.setPhase(.paused, now: 1).isEmpty)
        #expect(k.receive(.pause(id)) == nil)
        #expect(k.receive(.resume(id)) == .resume(id))
        #expect(k.setPhase(.recording, now: 2).isEmpty)
        #expect(k.receive(.stop(id)) == .stop(id))
        #expect(k.stop(now: 3).isEmpty)
        #expect(k.reconcile(now: 100, force: true).isEmpty)
    }

    @Test func phoneCommandsReachConfirmedWatch() {
        var k = WatchSessionCoordinator()
        let c = config(), id = c.sessionID
        _ = k.start(c, now: 0)
        #expect(k.receive(.status(WatchStatus(phase: .recording, sessionID: id))) == nil)
        #expect(k.setPhase(.paused, now: 1) == [.pause(id)])
        #expect(k.reconcile(now: 5) == [.pause(id)])
        #expect(k.receive(.status(WatchStatus(phase: .paused, sessionID: id))) == nil)
        #expect(k.reconcile(now: 60).isEmpty)
        #expect(k.stop(now: 61) == [.stop(id)])
        #expect(k.reconcile(now: 70) == [.stop(id)])
        #expect(k.receive(.status(WatchStatus(phase: .idle, sessionID: id))) == nil)
        #expect(k.reconcile(now: 90).isEmpty)
    }

    @Test func clubChangeIsRepeatedUntilTheWatchShowsIt() {
        var k = WatchSessionCoordinator()
        let c = config(), id = c.sessionID
        _ = k.start(c, now: 0)
        // Unconfirmed: the start command carries the new club.
        #expect(k.changeClub(.putter, now: 1).isEmpty)
        #expect(k.reconcile(now: 4) == [.start(c.with(club: .putter))])
        _ = k.receive(.status(WatchStatus(phase: .recording, sessionID: id, club: .putter)))
        #expect(k.reconcile(now: 60).isEmpty)
        #expect(k.changeClub(.driver, now: 61) == [.club(id, .driver)])
        #expect(k.changeClub(.driver, now: 61).isEmpty)
        #expect(k.reconcile(now: 65) == [.club(id, .driver)])
        _ = k.receive(.status(WatchStatus(phase: .recording, sessionID: id, club: .driver)))
        #expect(k.reconcile(now: 200).isEmpty)
    }

    @Test func distinguishesWristStopFromRelaunch() {
        var k = WatchSessionCoordinator()
        let c = config(), id = c.sessionID
        _ = k.start(c, now: 0)
        #expect(k.receive(.status(WatchStatus(phase: .idle, sessionID: id))) == nil) // stale, not yet confirmed
        k.receivedBatch(sessionID: id)
        #expect(k.receive(.status(WatchStatus(phase: .idle))) == nil)
        #expect(k.reconcile(now: 10) == [.start(c)])
        _ = k.receive(.status(WatchStatus(phase: .recording, sessionID: id)))
        #expect(k.receive(.status(WatchStatus(phase: .idle, sessionID: id))) == .stop(id))
    }

    /// A short calibration can end before the watch, still showing its last session, has joined.
    @Test func quickStopReachesAWatchThatHasNotJoinedYet() {
        var k = WatchSessionCoordinator()
        _ = k.receive(.status(WatchStatus(phase: .idle, sessionID: UUID())))
        let c = config(), id = c.sessionID
        _ = k.start(c, now: 0)
        #expect(k.stop(now: 2) == [.stop(id)])
        #expect(k.receive(.status(WatchStatus(phase: .recording, sessionID: id))) == nil)
        #expect(k.reconcile(now: 6) == [.stop(id)])
        _ = k.receive(.stop(id))
        #expect(k.reconcile(now: 20, force: true).isEmpty)
    }

    @Test func newSessionReplacesOneTheWatchWasStillRunning() {
        var k = WatchSessionCoordinator()
        let old = UUID()
        _ = k.receive(.status(WatchStatus(phase: .recording, sessionID: old))) // after a relaunch of the iPhone app
        #expect(k.isWatchRecordingAlone)
        let c = config()
        #expect(k.start(c, now: 0) == [.start(c)])
        _ = k.receive(.status(WatchStatus(phase: .recording, sessionID: old)))
        #expect(k.reconcile(now: 5) == [.start(c)])
        #expect(!k.isWatchRecordingAlone)
    }

    @Test func switchedWatchIsAskedToJoin() {
        var k = WatchSessionCoordinator()
        let c = config()
        _ = k.start(c, now: 0)
        _ = k.receive(.status(WatchStatus(phase: .recording, sessionID: c.sessionID)))
        #expect(k.reconcile(now: 1, force: true).isEmpty)
        k.watchChanged()
        #expect(!k.isConfirmed && k.reconcile(now: 2) == [.start(c)])
    }

    @Test func practiceContinuesInOneSession() {
        var k = WatchSessionCoordinator()
        let mine = config(), wrist = config()
        _ = k.start(mine, now: 0)
        #expect(k.receive(.start(wrist)) == nil)
        #expect(k.reconcile(now: 10, force: true) == [.start(mine)]) // started on both while out of reach
        // Ending it here ends it on the wrist, also when the watch never switched.
        #expect(k.stop(now: 11) == [.stop(mine.sessionID), .stop(wrist.sessionID)])
        #expect(k.hasPendingCommand && k.reconcile(now: 20) == [.stop(wrist.sessionID)])
        #expect(k.receive(.start(wrist)) == nil) // held up on the way, and over by now
        _ = k.receive(.status(WatchStatus(phase: .idle, sessionID: wrist.sessionID)))
        _ = k.receive(.stop(mine.sessionID))
        #expect(!k.hasPendingCommand && k.reconcile(now: 60, force: true).isEmpty)
    }
}

@Suite struct WatchLinkStoreTests {
    private func temporaryStore() -> WatchLinkStore {
        WatchLinkStore(directory: FileManager.default.temporaryDirectory.appending(path: "WatchLinkTests-\(UUID())"))
    }

    @Test func keepsReceivedFilesUntilRemoved() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let c = config()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).swb")
        try (MotionCodec.encode(batch(1, id: c.sessionID)) + MotionCodec.encode(batch(2, id: c.sessionID))).write(to: file)
        try store.receive(file: file, config: c)
        try FileManager.default.removeItem(at: file)
        try store.enqueue([batch(0, id: c.sessionID)], config: c)
        let deliveries = store.deliveries()
        #expect(deliveries.count == 1 && deliveries[0].config == c)
        #expect(deliveries[0].batches.map(\.sequence) == [0, 1, 2])
        store.remove(deliveries[0].files)
        #expect(store.deliveries().isEmpty)
    }

    @Test func persistsRecords() {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let record = WatchLinkRecord(config: config(), clock: synchronized(offset: 3), phoneWallOffset: 9)
        store.save([record.config.sessionID: record])
        #expect(store.loadRecords() == [record.config.sessionID: record])
    }

    /// Written by version 0.1.0, before configs carried tuning and goals.
    @Test func loadsRecordsFromTheFirstVersion() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let id = "6F1B2C3D-0000-4000-8000-000000000001"
        let good = """
        {"config":{"sessionID":"\(id)","startDate":780000000,"club":"driver","handedness":"left","watchWrist":"right",
        "watchCrown":"left","detectionSensitivity":0.5,"targets":{"tempoRatio":3,"tempoTolerance":0.3,"backswingDuration":0.8},
        "clubTargets":["driver",{"tempoRatio":3,"tempoTolerance":0.3,"backswingDuration":0.8,"hipTurnDegrees":45}],
        "hapticsEnabled":true,"saveWorkout":false,"isCalibration":false},
        "clock":{"configuration":{"maximumRoundTrip":2,"bucketDuration":30,"driftBound":5e-05,"interpolatedDriftBound":1e-05,
        "stepMargin":0.02,"maximumPoints":240},"points":[{"deviceTime":1000,"offset":50,"uncertainty":0.01}]},
        "phoneWallOffset":9,"coverage":{"ranges":[[1000,1010]]}}
        """
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        // The damaged neighbour is skipped.
        try Data("[{\"config\":{}},\(good)]".utf8).write(to: store.directory.appending(path: "sessions.json"))
        let records = store.loadRecords()
        let record = try #require(records[UUID(uuidString: id)!])
        #expect(records.count == 1)
        #expect(record.config.club == .driver && record.config.detectorTuning == nil && record.config.goalTitle == nil)
        #expect(abs(record.offset(at: 1005, wallClockOffset: nil).offset - 50) < 1e-9)
        #expect(record.coverage.contains(batch(0, start: 1001)))
    }

    @Test func relayHoldsEventsBrieflyForFirstListener() async {
        let relay = RemoteEventRelay()
        relay.send(.pause(UUID()), now: 0)
        let recent = UUID()
        relay.send(.stop(recent), now: 50)
        #expect(!relay.hasSubscribers)
        var iterator = relay.stream(now: 60).makeAsyncIterator()
        guard case .stop(recent) = await iterator.next() else { Issue.record("expected the recent event"); return }
    }

    @Test func statusExplainsNextStep() {
        var c = WatchLinkConditions(isActivated: true, isPaired: false, isInstalled: false, isReachable: false, canWake: false,
                                    phase: nil, hasJoined: false, isReceiving: false)
        #expect(c.state == .disconnected && c.detail!.contains("Pair"))
        c.isPaired = true
        #expect(c.detail!.contains("Install"))
        c.isInstalled = true
        #expect(c.state == .disconnected)
        c.canWake = true
        #expect(c.state == .ready)
        c.phase = .recording
        #expect(c.state == .disconnected)
        c.hasJoined = true
        #expect(c.state == .reconnecting)
        c.isReceiving = true
        #expect(c.state == .streaming && c.detail == nil)
    }

    @Test func statusReportsAnotherAppVersion() {
        typealias Match = WatchLinkConditions.AppMatch
        #expect(Match(watch: "0.2.0", phone: "0.2.0") == .same)
        #expect(Match(watch: nil, phone: "0.2.0") == .different && Match(watch: "0.1.0", phone: "0.2.0") == .different)
        var c = WatchLinkConditions(isActivated: true, isPaired: true, isInstalled: true, isReachable: true, canWake: true,
                                    phase: .recording, hasJoined: true, isReceiving: true, watchApp: .different)
        #expect(c.state == .streaming && c.detail?.contains("different version") == true)
        c.watchApp = .same
        #expect(c.detail == nil)
        c.phase = nil
        c.isRecordingAlone = true
        #expect(c.detail?.contains("earlier session") == true)
    }
}
