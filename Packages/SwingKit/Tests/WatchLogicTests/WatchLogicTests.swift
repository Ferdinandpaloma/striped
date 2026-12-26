import Foundation
import os
import SwingCore
import Testing
import simd
@testable import WatchLogic

/// `#expect` cannot wrap calls to mutating methods; a plain function can.
private func check(_ condition: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(condition, sourceLocation: sourceLocation)
}
private func sample(_ t: Double, rate: Double = 0) -> MotionSample {
    MotionSample(timestamp: t, attitude: .identity, rotationRate: Vector3(rate, 0, 0), userAcceleration: .zero, gravity: Vector3(0, 0, -1))
}
private func config(_ club: Club = .iron, id: UUID = UUID()) -> WatchSessionConfig {
    WatchSessionConfig(sessionID: id, startDate: Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded()), club: club, settings: UserSettings())
}

@Suite struct MotionTests {
    @Test func attitudeMapsGravityDown() {
        // Device rolled 90° about X: a device → reference rotation takes device gravity to -Z.
        let q = Quaternion(angle: .pi / 2, axis: Vector3(1, 0, 0))
        let gravity = q.inverse.act(Vector3(0, 0, -1))
        let converted = MotionConversion.attitude(x: q.x, y: q.y, z: q.z, w: q.w)
        check(MotionConversion.gravityResidual(attitude: converted, gravity: gravity) < 1e-9)
        check(MotionConversion.gravityResidual(attitude: converted.inverse, gravity: gravity) > 1)
    }

    @Test func decimatesPairsAcrossDeliveries() {
        var d = SampleDecimator(inputRate: 200)
        var out = d.process((0..<3).map { sample(Double($0) * 0.005, rate: Double($0)) })
        out += d.process((3..<200).map { sample(Double($0) * 0.005, rate: Double($0)) })
        check(out.count == 100)
        check(abs(out[1].rotationRate.x - 2.5) < 1e-9)
        check(abs(out[1].timestamp - 0.0125) < 1e-9)
        check(abs(simd_length(simd_double4(out[1].attitude.w, out[1].attitude.x, out[1].attitude.y, out[1].attitude.z)) - 1) < 1e-9)
        var pass = SampleDecimator(inputRate: 100)
        check(pass.process([sample(1), sample(2)]).count == 2)
    }

    @Test func decimatorDoesNotBridgeGaps() {
        var d = SampleDecimator(inputRate: 200)
        let out = d.process([sample(0), sample(1), sample(1.005)])
        check(out.map(\.timestamp) == [1.0025])
    }

    @Test func batchesHalfSecondsInOrder() {
        var a = BatchAssembler(sessionID: UUID(), firstSequence: 7)
        var batches = a.append((0..<130).map { sample(Double($0) * 0.01) }, wallClockOffset: 5)
        batches += a.append([sample(0.2), sample(.nan)], wallClockOffset: 5) // late and invalid samples are dropped
        batches += a.flush(wallClockOffset: 5).map { [$0] } ?? []
        check(batches.map(\.sequence) == [7, 8, 9])
        check(batches.flatMap(\.samples).count == 130)
        check(batches.allSatisfy { $0.wallClockOffset == 5 })
        check(a.flush(wallClockOffset: 5) == nil)
    }

    @Test func clockMatching() {
        check(MonotonicClock.matching(sampleTime: 99.5, uptime: 100, continuous: 5000) == .uptime)
        check(MonotonicClock.matching(sampleTime: 4999.5, uptime: 100, continuous: 5000) == .continuous)
    }

    @Test func groupsSamplesWithoutLosingAny() {
        var g = SampleGrouper(); var out: [MotionSample] = []
        for i in 0..<25 { out += g.add(sample(Double(i))) ?? [] }
        check(out.count == 20)
        out += g.drain()
        check(out.map(\.timestamp) == (0..<25).map(Double.init))
        check(g.drain().isEmpty)
    }

    @Test func stallNeedsTwoSilentChecks() {
        var s = StallDetector(limit: 3)
        check(!s.check(silence: 500)) // just woken from suspension
        check(!s.check(silence: 0.1))
        check(!s.check(silence: 4))
        check(s.check(silence: 6))
        check(!s.check(silence: 4)) // restarted: gets another chance
    }

    @Test func rate() throws {
        var m = RateMeter()
        for i in 0..<5 { m.add(count: 100, endingAt: Double(i)) }
        try check(abs(#require(m.rate) - 100) < 1e-9)
    }
}

@Suite struct MachineTests {
    @Test func localSessionAnnouncesItself() {
        var m = SessionMachine(); let c = config(); let id = c.sessionID
        check(m.handle(.start(c, .local)) == [.begin(c), .send(.start(c))])
        check(m.handle(.start(c, .remote)) == [.sendStatus]) // echo
        check(m.handle(.didStart) == [.sendStatus])
        check(m.handle(.pause(nil, .local)) == [.pauseRecording, .send(.pause(id)), .sendStatus])
        check(m.handle(.pause(id, .remote)) == [])
        check(m.handle(.resume(nil, .local)) == [.resumeRecording, .send(.resume(id)), .sendStatus])
        check(m.handle(.stop(nil, .local)) == [.finish, .send(.stop(id))])
        check(m.handle(.stop(id, .remote)) == [])
        check(m.handle(.didStop) == [.sendStatus])
        check(m.handle(.start(c, .remote)) == [.send(.stop(id)), .sendStatus]) // ended sessions never restart
        check(m.linkSessionID == id)
        check(m.phase == .idle)
    }

    @Test func remoteCommandsAreNeverEchoed() {
        var m = SessionMachine(); let c = config(); let id = c.sessionID
        var effects = m.handle(.start(c, .remote)) + m.handle(.didStart)
        effects += m.handle(.pause(id, .remote)) + m.handle(.resume(id, .remote)) + m.handle(.stop(id, .remote)) + m.handle(.didStop)
        check(!effects.contains { if case .send = $0 { true } else { false } })
        check(m.handle(.stop(UUID(), .remote)) == [])
    }

    @Test func clubChangeRetunesOnceAndAlwaysAnswers() {
        var m = SessionMachine(); let c = config(); let id = c.sessionID
        check(m.handle(.changeClub(id, .putter)) == []) // nothing running
        _ = m.handle(.start(c, .remote)); _ = m.handle(.didStart)
        check(m.handle(.changeClub(id, .putter)) == [.changeClub(c.with(club: .putter)), .sendStatus])
        check(m.config?.targets == .defaults(for: .putter))
        check(m.handle(.changeClub(id, .putter)) == [.sendStatus])
        check(m.handle(.changeClub(UUID(), .driver)) == [])
    }

    @Test func phoneSessionReplacesLocalOne() {
        var m = SessionMachine(); let a = config(), b = config(.driver)
        _ = m.handle(.start(a, .local)); _ = m.handle(.didStart)
        check(m.handle(.start(b, .remote)) == [.finish])
        check(m.handle(.didStop) == [.begin(b)])
        check(m.config == b)
    }

    @Test func stopWhileStarting() {
        var m = SessionMachine(); let a = config()
        _ = m.handle(.start(a, .remote))
        check(m.handle(.stop(a.sessionID, .remote)) == [])
        check(m.handle(.didStart) == [.finish])
    }

    @Test func failureReturnsToIdle() {
        var m = SessionMachine(); let a = config()
        _ = m.handle(.start(a, .local))
        check(m.handle(.didFail) == [.send(.stop(a.sessionID)), .sendStatus])
        check(m.phase == .idle)
    }

    @Test func otherSessionsAreIgnored() {
        var m = SessionMachine(); _ = m.handle(.start(config(), .local)); _ = m.handle(.didStart)
        check(m.handle(.stop(UUID(), .remote)) == [])
        check(m.phase == .recording)
    }
}

@Suite struct SupportTests {
    @Test func preferencesKeepPhoneChoices() {
        var s = UserSettings(); s.handedness = .left; s.watchWrist = .right; s.saveWorkouts = true
        s.targets[.driver] = SwingTargets(tempoRatio: 2.7, backswingDuration: 0.9)
        var p = WatchPreferences()
        p.adopt(WatchSessionConfig(sessionID: UUID(), startDate: Date(), club: .driver, settings: s))
        let d = p.makeConfig(club: .driver, date: Date()), putt = p.makeConfig(club: .putter, date: Date())
        check(d.handedness == .left && d.watchWrist == .right && d.saveWorkout && d.targets.tempoRatio == 2.7)
        check(putt.targets == .defaults(for: .putter))
        s.targets[.putter] = SwingTargets(tempoRatio: 1.8, backswingDuration: 0.6)
        p.adopt(WatchSessionConfig(sessionID: UUID(), startDate: Date(), club: .driver, settings: s))
        check(p.makeConfig(club: .putter, date: Date()).targets.tempoRatio == 1.8) // never played, still known
        let before = p
        p.adopt(WatchSessionConfig(sessionID: UUID(), startDate: Date(), club: .iron, settings: s, isCalibration: true))
        check(p == before)
        check(d.isOnTarget(2.9) && !d.isOnTarget(3.2))
    }

    @Test func tallyAvoidsDoubleHaptics() {
        let t = Date(); var tally = SwingTally()
        check(tally.detectedLocally(tempo: 3, isOnTarget: true, at: t))
        check(tally.count == 1)
        check(!tally.received(SwingSummary(count: 1, tempoRatio: 3.1, isOnTarget: true), isCaughtUp: true, at: t + 2))
        check(tally.count == 1 && tally.tempo == 3.1)
        // iPhone first, then the slower local detection.
        check(tally.received(SwingSummary(count: 2, tempoRatio: 2, isOnTarget: false), isCaughtUp: true, at: t + 20))
        check(!tally.detectedLocally(tempo: 2, isOnTarget: false, at: t + 21))
        check(tally.count == 2)
    }

    @Test func tallyKeepsOfflineSwingsDuringBacklog() {
        let t = Date(); var tally = SwingTally()
        for i in 0..<5 { _ = tally.detectedLocally(tempo: 3, isOnTarget: true, at: t + Double(i) * 30) }
        check(!tally.received(SwingSummary(count: 1, tempoRatio: 3, isOnTarget: true), isCaughtUp: false, at: t + 200))
        check(tally.count == 5)
        // Once caught up, the iPhone's lower count wins.
        _ = tally.received(SwingSummary(count: 4, tempoRatio: 3, isOnTarget: true), isCaughtUp: true, at: t + 210)
        check(tally.count == 4)
    }

    @Test func pathBelongsToTheLatestSwing() throws {
        let t = Date(); var tally = SwingTally()
        let path = try #require(PathSketch(x: [0, 1, 2, 3], y: [0, 1, 1, 0], top: 1, impact: 3))
        let goal = GoalProgress(goal: PracticeGoal(kind: .steadyTempo, startDate: t), level: 2, isComplete: false,
                                currentSet: [true, false], requiredHits: 6, requirement: "")
        _ = tally.detectedLocally(tempo: 3, isOnTarget: true, at: t)
        _ = tally.received(SwingSummary(count: 1, tempoRatio: 3, isOnTarget: true, path: path, goal: goal), isCaughtUp: true, at: t + 1)
        check(tally.path == path && tally.goal == goal)
        _ = tally.detectedLocally(tempo: 2, isOnTarget: false, at: t + 20)
        check(tally.path == nil && tally.goal == goal)
    }

    @Test func tuningReachesTheWatchDetector() {
        var s = UserSettings(), tuning = DetectorTuning()
        tuning.peakRateScale = 0.8
        s.detectorTuning = [StrokeType.full.rawValue: tuning]
        s.goal = PracticeGoal(kind: .quietHead, startDate: Date())
        let c = WatchSessionConfig(sessionID: UUID(), startDate: Date(), club: .driver, settings: s)
        check(c.detectorSettings.detectorTuning == s.detectorTuning)
        var p = WatchPreferences()
        p.adopt(c)
        let local = p.makeConfig(club: .iron, date: Date())
        check(local.detectorTuning == s.detectorTuning && local.goalTitle == c.goalTitle)
    }

    @Test func forgottenSessionsEnd() {
        let t = Date(timeIntervalSince1970: 0)
        check(!SessionPolicy.shouldStop(.recording, lastActivity: t, now: t + 19 * 60))
        check(SessionPolicy.shouldStop(.recording, lastActivity: t, now: t + 21 * 60))
        check(!SessionPolicy.shouldStop(.paused, lastActivity: t, now: t + 21 * 60))
        check(SessionPolicy.shouldStop(.paused, lastActivity: t, now: t + 61 * 60))
        check(!SessionPolicy.shouldStop(.idle, lastActivity: t, now: t + 1e6))
    }

    @Test func noticeShowsTheMostImportantProblem() {
        func notice(recording: Bool = true, denied: Bool = false, missing: Bool = false, awake: Bool = false,
                    reachable: Bool = true, pending: Int = 0) -> WatchNotice? {
            WatchNotice(isRecording: recording, isMotionDenied: denied, isMotionMissing: missing, recordsOnlyWhileAwake: awake,
                        isPhoneReachable: reachable, pendingCount: pending)
        }
        check(notice(pending: 2) == nil)
        check(notice(pending: 9) == .sending(9))
        check(notice(recording: false, pending: 1) == .sending(1))
        check(notice(recording: false, reachable: false) == nil)
        check(notice(reachable: false, pending: 9) == .savingOnWatch)
        check(notice(missing: true, awake: true, reachable: false) == .noMotion)
        check(notice(denied: true, missing: true) == .motionDenied)
    }

    @Test func timerExcludesPauses() {
        let t = Date(); var timer = ActiveTimer()
        timer.run(at: t); timer.pause(at: t + 10); timer.run(at: t + 100)
        check(abs(timer.elapsed(at: t + 105) - 15) < 1e-6)
    }

    @Test func commandQueueCollapses() {
        var q = CommandQueue(); let c = config(); let id = c.sessionID
        q.add(.start(c)); q.add(.pause(id)); q.add(.resume(id))
        check(q.commands == [.start(c), .resume(id)])
        q.add(.stop(id))
        check(q.commands.isEmpty)
        q.add(.pause(id)); q.add(.stop(id))
        check(q.drain() == [.stop(id)])
        check(q.commands.isEmpty)
        q.add(.missedSwing(id, watchTime: 5)); q.add(.missedSwing(id, watchTime: 9))
        check(q.drain() == [.missedSwing(id, watchTime: 5), .missedSwing(id, watchTime: 9)])
    }
}

@Suite struct LedgerTests {
    let t = Date(timeIntervalSince1970: 0), id = UUID()
    func key(_ i: Int) -> OutboxLedger.Key { .init(sessionID: id, sequence: i) }

    @Test func windowOrderAndRetry() {
        var l = OutboxLedger()
        for i in 0..<5 { l.add(key(i), at: t + Double(i)) }
        check(l.nextToSend(at: t + 5) == [key(0), key(1), key(2)])
        check(l.nextToSend(at: t + 5).isEmpty)
        l.acknowledge(key(1), at: t + 5)
        l.fail(key(0), at: t + 5); l.fail(key(2), at: t + 5)
        check(l.nextToSend(at: t + 5.5).isEmpty) // backoff
        check(l.nextToSend(at: t + 6.1) == [key(0), key(2), key(3)])
        check(l.count == 4)
    }

    @Test func missingReplyTimesOut() {
        var l = OutboxLedger()
        l.add(key(0), at: t)
        _ = l.nextToSend(at: t)
        check(l.nextToSend(at: t + 11).isEmpty)
        check(l.nextToSend(at: t + 13) == [key(0)])
    }

    @Test func refusedBatchesBecomeAFileSoon() {
        var l = OutboxLedger()
        l.add(key(0), at: t)
        _ = l.nextToSend(at: t)
        l.refuse(key(0), at: t)
        check(l.count == 1 && !l.shouldBundle(at: t + 5) && l.shouldBundle(at: t + 16))
        l.acknowledge(key(0), at: t + 16)
        l.add(key(1), at: t + 17)
        check(!l.shouldBundle(at: t + 60))
    }

    @Test func bundlesAfterLongSilenceOnly() {
        var l = OutboxLedger()
        for i in 0..<9 { l.add(key(i), at: t) }
        check(!l.shouldBundle(at: t + 100))
        check(l.shouldBundle(at: t + 121))
        _ = l.nextToSend(at: t + 121); l.acknowledge(key(0), at: t + 121)
        check(!l.shouldBundle(at: t + 122)) // draining again
        check(l.take(session: id).map(\.sequence) == Array(1..<9))
        check(l.count == 0)
    }
}

final class FakeTransport: BatchTransport {
    struct State { var reachable = true; var reply: Data? = Data([1]); var sent: [MotionBatch] = []; var files: [(URL, UUID, Data)] = [] }
    let state = OSAllocatedUnfairLock(initialState: State())
    var isReachable: Bool { state.withLock { $0.reachable } }
    func send(_ data: Data, completion: @escaping @Sendable (Data?) -> Void) {
        let reply = state.withLock { s -> Data? in
            if s.reply == Data([1]), case .batch(let b)? = try? LinkEnvelope.decode(data) { s.sent.append(b) }
            return s.reply
        }
        completion(reply)
    }
    func transfer(_ file: URL, sessionID: UUID, config: Data) -> Bool { state.withLock { $0.files.append((file, sessionID, config)) }; return true }
    func transferringFileNames() -> Set<String> { [] }
}

@Suite struct OutboxTests {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let transport = FakeTransport()
    func box() -> Outbox { Outbox(directory: root, transport: transport) { _ in } }
    func batch(_ c: WatchSessionConfig, _ i: Int) -> MotionBatch {
        MotionBatch(sessionID: c.sessionID, source: .watch, sequence: i, samples: [sample(Double(i))], wallClockOffset: 1)
    }
    var leftovers: Int { (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects.count) ?? 0 }

    @Test func liveDeliveryEmptiesDisk() async throws {
        let o = box(), c = config()
        try await o.open(c)
        for i in 0..<20 { try await o.enqueue(batch(c, i)) }
        await o.close(c.sessionID, keepUndelivered: true)
        check(transport.state.withLock { $0.sent.map(\.sequence) } == Array(0..<20))
        check(transport.state.withLock { $0.files.count } == 0)
        check(leftovers == 0)
    }

    @Test func offlineSessionBecomesOneFileAndSurvivesFailure() async throws {
        transport.state.withLock { $0.reachable = false }
        let o = box(), c = config(.driver)
        try await o.open(c)
        for i in 0..<20 { try await o.enqueue(batch(c, i)) }
        await check(o.pendingCount == 20)
        await o.close(c.sessionID, keepUndelivered: true)
        let (file, id, meta) = try #require(transport.state.withLock { $0.files.first })
        check(id == c.sessionID)
        try check(JSONDecoder().decode(WatchSessionConfig.self, from: meta) == c)
        check(MotionCodec.decodeAll(try Data(contentsOf: file)).map(\.sequence) == Array(0..<20))
        await o.transferFinished(fileName: file.lastPathComponent, succeeded: false)
        await check(o.pendingCount == 1)
        // Next launch retries, then cleans up.
        let next = box()
        await next.recoverLeftovers(excluding: nil)
        check(transport.state.withLock { $0.files.count } == 2)
        await next.transferFinished(fileName: file.lastPathComponent, succeeded: true)
        check(leftovers == 0)
    }

    @Test func wrongReplyKeepsData() async throws {
        transport.state.withLock { $0.reply = Data([0]) }
        let o = box(), c = config()
        try await o.open(c)
        try await o.enqueue(batch(c, 0))
        try await Task.sleep(for: .milliseconds(100))
        await check(o.pendingCount == 1)
        transport.state.withLock { $0.reply = Data([1]) }
        await o.connectionRestored()
        try await Task.sleep(for: .milliseconds(100))
        await check(o.pendingCount == 0)
        try await o.enqueue(batch(c, 1)) // the open session's folder is still there
    }

    @Test func crashedSessionResumesLiveDelivery() async throws {
        transport.state.withLock { $0.reachable = false }
        let c = config(), first = box()
        try await first.open(c)
        for i in 0..<3 { try await first.enqueue(batch(c, i)) }
        transport.state.withLock { $0.reachable = true }
        let second = box()
        try await second.open(c)
        await second.resume(c.sessionID)
        await second.close(c.sessionID, keepUndelivered: true)
        check(transport.state.withLock { $0.sent.map(\.sequence) } == [0, 1, 2])
    }

    @Test func veryOldLeftoversAreDiscarded() async throws {
        transport.state.withLock { $0.reachable = false }
        var old = config(), recent = config()
        old.startDate = Date().addingTimeInterval(-Outbox.maximumAge - 60)
        recent.startDate = Date().addingTimeInterval(-3600)
        let o = box()
        for c in [old, recent] { try await o.open(c); try await o.enqueue(batch(c, 0)) }
        await box().recoverLeftovers(excluding: nil)
        check(transport.state.withLock { $0.files.map(\.1) } == [recent.sessionID])
        check(leftovers == 3) // folder, config and bundle of the recent session
    }

    @Test func calibrationLeftoversAreDiscarded() async throws {
        transport.state.withLock { $0.reachable = false }
        var c = config()
        c.isCalibration = true
        let o = box()
        try await o.open(c)
        try await o.enqueue(batch(c, 0))
        let next = box() // as after a crash
        await next.recoverLeftovers(excluding: nil)
        #expect(leftovers == 0)
        try await o.open(c)
        try await o.enqueue(batch(c, 1))
        await o.close(c.sessionID, keepUndelivered: false)
        check(leftovers == 0 && transport.state.withLock { $0.files.isEmpty })
    }
}
