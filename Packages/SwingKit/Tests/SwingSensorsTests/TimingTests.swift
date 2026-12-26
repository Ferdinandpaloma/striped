import Foundation
import simd
import SwingCore
import Testing
@testable import SwingSensors

func sample(_ t: TimeInterval, attitude: Quaternion = .identity, gravity: Vector3 = [0, 0, -1]) -> MotionSample {
    MotionSample(timestamp: t, attitude: attitude, rotationRate: .zero, userAcceleration: .zero, gravity: gravity)
}

func batch(_ sequence: Int, id: UUID = UUID(), start: TimeInterval? = nil, wall: TimeInterval? = nil) -> MotionBatch {
    let t = start ?? 1000 + Double(sequence) * 0.25
    return MotionBatch(sessionID: id, source: .watch, sequence: sequence,
                       samples: (0..<25).map { sample(t + Double($0) * 0.01) }, wallClockOffset: wall)
}

@Suite struct ClockSynchronizerTests {
    @Test func prefersFastestRoundTrip() throws {
        var c = ClockSynchronizer()
        #expect(c.offset(at: 0) == nil)
        // True offset 500. The slow exchange is asymmetric and wrong by 90 ms.
        c.addRoundTrip(sent: 600, received: 600.2, deviceTime: 100.19)
        c.addRoundTrip(sent: 601, received: 601.01, deviceTime: 101.005)
        c.addRoundTrip(sent: 602, received: 602.3, deviceTime: 102.01)
        let o = try #require(c.offset(at: 102))
        #expect(abs(o.offset - 500) < 1e-6)
        #expect(o.uncertainty < 0.0052)
    }

    @Test func rejectsUselessExchanges() {
        var c = ClockSynchronizer()
        #expect(c.addRoundTrip(sent: 10, received: 9, deviceTime: 1) == false)
        #expect(c.addRoundTrip(sent: 10, received: 15, deviceTime: 1) == false)
        #expect(!c.isSynchronized)
    }

    @Test func toleratesDriftOverAnHourAndBoundsError() throws {
        var c = ClockSynchronizer()
        func truth(_ device: Double) -> Double { 500 + device * 30e-6 }
        for i in 0...360 {
            let device = Double(i) * 10
            let delay = 0.01 + Double((i * 37) % 11) * 0.004
            let up = delay * (i % 2 == 0 ? 0.3 : 0.7) // asymmetric
            let phone = device + truth(device)
            c.addRoundTrip(sent: phone - up, received: phone - up + delay, deviceTime: device)
            let o = try #require(c.offset(at: device))
            #expect(abs(o.offset - truth(device)) <= o.uncertainty + 1e-9)
            #expect(abs(o.offset - truth(device)) < 0.012)
        }
        #expect(c.points.count <= 122)
    }

    @Test func interpolatesAcrossAnOfflineHour() throws {
        var c = ClockSynchronizer()
        c.addRoundTrip(sent: 500, received: 500.01, deviceTime: 0.005)
        c.addRoundTrip(sent: 4100.1, received: 4100.11, deviceTime: 3600.005) // 100 ms drift
        let middle = try #require(c.offset(at: 1800))
        #expect(abs(middle.offset - 500.05) < 0.001)
        #expect(middle.uncertainty < 0.03)
    }

    @Test func recoversFromClockStep() throws {
        var c = ClockSynchronizer()
        c.addRoundTrip(sent: 500, received: 500.01, deviceTime: 0.005)
        c.addRoundTrip(sent: 530, received: 530.05, deviceTime: 20.025)
        #expect(abs(try #require(c.offset(at: 21)).offset - 510) < 1e-6)
        #expect(c.points.count == 1)
    }

    @Test func mapperNeverRunsBackwards() {
        var m = MonotonicClockMapper()
        var last = -Double.infinity
        for i in 0..<2000 {
            let offset = i < 500 ? 10.0 : i < 1000 ? 9.9 : 12
            let out = m.map(Double(i) * 0.01, offset: offset)
            #expect(out > last)
            last = out
        }
        #expect(abs(last - (19.99 + 12)) < 1e-6)
        m.deviceClockRestarted()
        let restarted = m.map(0, offset: 31)
        #expect(restarted > last)
    }

    @Test func mapperDoesNotSquashASwingAfterThePhoneSlept() {
        var m = MonotonicClockMapper()
        _ = m.map(0, offset: 100)
        // The iPhone slept for a minute, so the offset fell by 60 s.
        let start = m.map(0.01, offset: 40)
        let end = m.map(1.01, offset: 40)
        #expect(abs((end - start) - 1) < 0.06)
        #expect(m.error(from: 40) > 59)
    }

    @Test func mapperConvergesDownwardGradually() {
        var m = MonotonicClockMapper()
        _ = m.map(0, offset: 1)
        let early = m.map(0.01, offset: 0.98)
        #expect(early > 1.009) // no visible jump
        var out = 0.0
        for i in 2...200 { out = m.map(Double(i) * 0.01, offset: 0.98) }
        #expect(abs(out - 2.98) < 1e-9)
    }
}

@Suite struct ArrivalClockAlignerTests {
    @Test func detectsSharedClock() throws {
        var a = ArrivalClockAligner(configuration: .init(nominalLatency: 0.06))
        #expect(a.offset == nil)
        for i in 0..<100 { a.observe(timestamp: Double(i) * 0.04, arrival: Double(i) * 0.04 + 0.08 + Double(i % 7) * 0.01) }
        #expect(a.sharesPhoneClock == true)
        #expect(try #require(a.offset).offset == 0)
        #expect(abs(a.offset!.uncertainty - 0.08) < 1e-9)
    }

    @Test func alignsForeignClockByMinimumDelay() throws {
        var a = ArrivalClockAligner(configuration: .init(nominalLatency: 0.06))
        for i in 0..<100 { a.observe(timestamp: Double(i) * 0.04, arrival: 5000 + Double(i) * 0.04 + 0.06 + Double(i % 5) * 0.03) }
        #expect(a.sharesPhoneClock == false)
        #expect(abs(try #require(a.offset).offset - 5000) < 1e-6)
        #expect(a.offset!.uncertainty == 0.06)
    }

    @Test func followsDrift() throws {
        var a = ArrivalClockAligner(configuration: .init(nominalLatency: 0.06))
        // Sensor clock slow by 100 ppm: the offset grows, which a global minimum would miss.
        for i in 0..<36_000 {
            let arrival = 5000 + Double(i) * 0.1
            a.observe(timestamp: Double(i) * 0.1 * (1 - 100e-6), arrival: arrival + 0.06)
        }
        #expect(abs(try #require(a.offset).offset - 5000.36) < 0.01)
    }

    @Test func unwrapsTimestamps() {
        var u = TimestampUnwrapper(period: 100)
        var out: [TimeInterval] = []
        for raw in [98, 99.5, 1, 50, 99, 2] { out.append(u.unwrap(raw)) }
        #expect(out == [98, 99.5, 101, 150, 199, 202])
    }
}

@Suite struct BatchReordererTests {
    @Test func restoresOrder() {
        var r = BatchReorderer()
        #expect(r.insert(batch(0), now: 0).ready.map(\.sequence) == [0])
        #expect(r.insert(batch(2), now: 0.1).ready.isEmpty)
        #expect(r.insert(batch(1), now: 0.2).ready.map(\.sequence) == [1, 2])
    }

    @Test func gapWaitIsBounded() {
        var r = BatchReorderer()
        _ = r.insert(batch(0), now: 0)
        _ = r.insert(batch(2), now: 0.1)
        _ = r.insert(batch(3), now: 0.3)
        #expect(r.expire(now: 0.5).isEmpty)
        #expect(r.expire(now: 0.9).map(\.sequence) == [2, 3])
        #expect(r.insert(batch(1), now: 1).late?.sequence == 1)
        #expect(r.insert(batch(4), now: 1).ready.map(\.sequence) == [4])
    }

    @Test func joinsMidStream() {
        var r = BatchReorderer()
        #expect(r.insert(batch(40), now: 0).ready.map(\.sequence) == [40])
        var early = BatchReorderer()
        #expect(early.insert(batch(1), now: 0).ready.isEmpty)
        #expect(early.insert(batch(0), now: 0.1).ready.map(\.sequence) == [0, 1])
    }

    @Test func acceptsRestartedSequence() {
        var r = BatchReorderer()
        _ = r.insert(batch(50), now: 0)
        let (ready, late) = r.insert(batch(0, start: 5000), now: 1)
        #expect(ready.map(\.sequence) == [0] && late == nil)
        #expect(r.insert(batch(1, start: 5000.25), now: 1).ready.map(\.sequence) == [1])
    }

    @Test func coverageMergesAndDetectsRepeats() {
        var c = TimeCoverage()
        c.insert(batch(0)); c.insert(batch(2))
        #expect(c.ranges.count == 2 && !c.contains(batch(1)) && c.contains(batch(2)))
        c.insert(batch(1))
        #expect(c.ranges.count == 1)
    }
}

@Suite struct ReconnectionMachineTests {
    @Test func backsOffAndRecovers() {
        var m = ReconnectionMachine()
        #expect((1...7).map(m.delay) == [0.5, 1, 2, 4, 8, 15, 15])
        m.connected()
        #expect(m.poll(now: 0) == false)
        m.lost(now: 10)
        m.lost(now: 10.4) // repeated reports do not postpone the attempt
        #expect(m.poll(now: 10.4) == false)
        #expect(m.poll(now: 10.5) == true)
        #expect(m.poll(now: 10.6) == false)
        m.attemptFailed(now: 11)
        #expect(m.state == .waiting(attempt: 2, until: 12))
        #expect(m.poll(now: 12) == true)
        // No answer counts as failure after the timeout.
        #expect(m.poll(now: 20) == false)
        #expect(m.state == .waiting(attempt: 3, until: 22))
        m.connected()
        #expect(!m.isRecovering)
    }

    @Test func canGiveUp() {
        var c = ReconnectionMachine.Configuration()
        c.maximumAttempts = 1
        var m = ReconnectionMachine(configuration: c)
        m.lost(now: 0)
        #expect(m.poll(now: 1) == true)
        m.attemptFailed(now: 1)
        #expect(m.poll(now: 100) == false)
        #expect(m.state == .gaveUp)
    }
}
