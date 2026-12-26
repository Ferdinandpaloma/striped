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

    @Test func doesNotOverrideAnotherWristSession() {
        var k = WatchSessionCoordinator()
        let mine = config(), wrist = config()
        _ = k.start(mine, now: 0)
        #expect(k.receive(.start(wrist)) == nil)
        #expect(k.reconcile(now: 10, force: true).isEmpty)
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
}
