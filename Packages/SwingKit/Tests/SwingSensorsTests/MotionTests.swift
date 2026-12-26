import Foundation
import simd
import SwingCore
import Testing
@testable import SwingSensors

@Suite struct AttitudeTests {
    private let tilted = Quaternion(angle: 1, axis: [1, 0.3, 0.2])

    @Test func errorIsZeroForDeviceToReference() {
        let gravity = tilted.inverse.act([0, 0, -1])
        #expect(AttitudeConvention.error(attitude: tilted, gravity: gravity) < 1e-6)
        #expect(AttitudeConvention.error(attitude: tilted.inverse, gravity: gravity) > 0.5)
        #expect(AttitudeConvention.error(attitude: tilted, gravity: .zero) == .pi)
    }

    @Test func resolverKeepsCorrectAttitude() {
        var r = AttitudeResolver()
        for _ in 0..<100 { #expect(r.resolve(tilted, gravity: tilted.inverse.act([0, 0, -1])) == tilted.normalized) }
        #expect(!r.isBadFit && r.convention == .deviceToReference)
    }

    @Test func resolverCorrectsInvertedAttitude() {
        var r = AttitudeResolver()
        var last = Quaternion.identity
        for _ in 0..<100 { last = r.resolve(tilted.inverse, gravity: tilted.inverse.act([0, 0, -1])) }
        #expect(last.angle(to: tilted) < 1e-6 && !r.isBadFit)
    }

    @Test func resolverReportsNonsense() {
        var r = AttitudeResolver()
        for _ in 0..<100 { _ = r.resolve(tilted, gravity: [1, 0, 0]) }
        #expect(r.isBadFit)
    }
}

@Suite struct OrientationFilterTests {
    @Test func levelsFromAccelerometer() {
        var f = OrientationFilter()
        let s = f.process(IMUReading(timestamp: 0, rotationRate: .zero, specificForce: [0, 1, 0]))
        #expect(simd_length(s.gravity - Vector3(0, -1, 0)) < 1e-6)
        #expect(simd_length(s.userAcceleration) < 1e-6)
        #expect(simd_length(s.attitude.act(s.gravity) - Vector3(0, 0, -1)) < 1e-6)
    }

    @Test func tracksRotationAndUpsideDownStart() {
        var f = OrientationFilter()
        // 90° about vertical in one second.
        for i in 0...100 { _ = f.process(IMUReading(timestamp: Double(i) / 100, rotationRate: [0, 0, .pi / 2], specificForce: [0, 0, 1])) }
        let q = f.process(IMUReading(timestamp: 1.01, rotationRate: .zero, specificForce: [0, 0, 1])).attitude
        #expect(abs(q.twist(about: [0, 0, 1]) - .pi / 2) < 0.02)
        var down = OrientationFilter()
        let s = down.process(IMUReading(timestamp: 0, rotationRate: .zero, specificForce: [0, 0, -1]))
        #expect(simd_length(s.gravity - Vector3(0, 0, 1)) < 1e-6)
    }

    @Test func removesGyroTiltDriftButIgnoresSwingAcceleration() {
        var f = OrientationFilter()
        var tilt = 0.0
        for i in 0...3000 {
            let s = f.process(IMUReading(timestamp: Double(i) / 100, rotationRate: [0.02, 0, 0], specificForce: [0, 0, 1]))
            tilt = acos(min(1, -s.gravity.z))
        }
        #expect(tilt < 0.03) // integration alone would reach 0.6 rad
        let before = f.process(IMUReading(timestamp: 30.01, rotationRate: .zero, specificForce: [0, 0, 1])).attitude
        let after = f.process(IMUReading(timestamp: 30.02, rotationRate: .zero, specificForce: [8, 0, 1])).attitude
        #expect(before.angle(to: after) < 1e-6)
    }

    @Test func usesSensorAttitudeWhenProvided() {
        var f = OrientationFilter()
        let q = Quaternion(angle: 0.4, axis: [0, 1, 0])
        #expect(f.process(IMUReading(timestamp: 0, rotationRate: .zero, specificForce: [0, 0, 1], attitude: q)).attitude.angle(to: q) < 1e-6)
    }
}

@Suite struct SampleBatcherTests {
    @Test func batchesQuarterSecondsInSequence() {
        var b = SampleBatcher(sessionID: UUID(), source: .phone)
        var out: [MotionBatch] = []
        for i in 0..<200 { if let x = b.append(sample(50 + Double(i) * 0.01), arrival: 0) { out.append(x) } }
        if let x = b.flush() { out.append(x) }
        #expect(out.map(\.sequence) == Array(0..<out.count))
        #expect(out.flatMap(\.samples).count == 200)
        #expect(out[0].samples.count == 26)
        #expect(abs(b.observedRate! - 100) < 1)
        #expect(b.append(sample(1), arrival: 0) == nil)
        #expect(b.flush() == nil)
    }

    @Test func alignedStreamStaysMonotonicAcrossReconnect() {
        var b = SampleBatcher(sessionID: UUID(), source: .headphones, aligner: .init(configuration: .init(nominalLatency: 0.06)))
        var out: [MotionBatch] = []
        for i in 0..<100 { if let x = b.append(sample(Double(i) * 0.04), arrival: 900 + Double(i) * 0.04 + 0.06) { out.append(x) } }
        if let x = b.discontinuity(clockRestarted: true) { out.append(x) }
        for i in 0..<100 { if let x = b.append(sample(Double(i) * 0.04), arrival: 910 + Double(i) * 0.04 + 0.06) { out.append(x) } }
        let times = out.flatMap(\.samples).map(\.timestamp)
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        #expect(abs(times[0] - 900) < 0.001 && abs(times.last! - 913.96) < 0.2)
    }
}

@Suite struct SensorClockTests {
    private func run(_ second: (Int) -> (TimeInterval, TimeInterval)) -> [TimeInterval] {
        var b = SampleBatcher(sessionID: UUID(), source: .headphones, aligner: .init(configuration: .init(nominalLatency: 0.06)))
        var out: [MotionBatch] = []
        for i in 0..<100 { if let x = b.append(sample(500 + Double(i) * 0.04), arrival: 900 + Double(i) * 0.04 + 0.06) { out.append(x) } }
        for i in 0..<100 {
            let (time, arrival) = second(i)
            if let x = b.append(sample(time), arrival: arrival) { out.append(x) }
        }
        if let x = b.flush() { out.append(x) }
        #expect(out.map(\.sequence) == Array(0..<out.count))
        return out.flatMap(\.samples).map(\.timestamp)
    }

    /// Nobody reports the restart: the connection event was missed while the app was suspended.
    @Test(arguments: [0.0, 90_000]) func followsAnUnannouncedClockRestart(newBase: TimeInterval) {
        let times = run { (newBase + Double($0) * 0.04, 906 + Double($0) * 0.04 + 0.06) }
        #expect(times.count == 200)
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        #expect(abs(times[100] - 906) < 0.001 && abs(times[199] - 909.96) < 0.001)
    }

    @Test func slowDeliveryIsNotARestart() {
        // Samples held up by the radio for 3 s, then delivered together.
        let times = run { (504 + Double($0) * 0.04, 908.1 + Double($0) * 0.001) }
        #expect(abs(times[199] - 907.96) < 0.01)
    }

    @Test func dropsNonFiniteSamples() {
        var b = SampleBatcher(sessionID: UUID(), source: .phone)
        _ = b.append(sample(.nan), arrival: 0)
        _ = b.append(sample(1, gravity: [0, .infinity, 0]), arrival: 0)
        #expect(b.flush() == nil)
    }
}

@Suite struct HeadingContinuityTests {
    private func turning(_ t: Double, rate: Double, heading: Double) -> MotionSample {
        let q = Quaternion(angle: heading, axis: [0, 0, 1]) * Quaternion(angle: 0.3, axis: [1, 0, 0])
        return MotionSample(timestamp: t, attitude: q, rotationRate: q.inverse.act([0, 0, rate]), userAcceleration: .zero,
                            gravity: q.inverse.act([0, 0, -1]))
    }

    @Test func removesAJumpTheGyroDidNotSee() {
        var h = HeadingContinuity()
        for i in 0..<100 {
            let t = Double(i) * 0.04, heading = 2 * t
            let out = h.process(turning(t, rate: 2, heading: heading + (i >= 50 ? 1.2 : 0)))
            #expect(out.attitude.angle(to: turning(t, rate: 2, heading: heading).attitude) < 0.01)
            #expect(simd_length(out.attitude.act(out.gravity) - Vector3(0, 0, -1)) < 1e-9)
        }
        #expect(h.jumpCount == 1)
    }

    @Test func keepsRealTurnsAndNewHeadingsAfterAGap() {
        var h = HeadingContinuity()
        for i in 0..<100 { // up to 8 rad/s, changing quickly
            let rate = 8 * sin(Double(i) * 0.4)
            let out = h.process(turning(Double(i) * 0.04, rate: rate, heading: 0.8 * (1 - cos(Double(i) * 0.4))))
            #expect(out.attitude.angle(to: turning(0, rate: 0, heading: 0.8 * (1 - cos(Double(i) * 0.4))).attitude) < 1e-6)
        }
        let later = turning(10, rate: 0, heading: 2.5)
        #expect(h.process(later).attitude.angle(to: later.attitude) < 1e-6 && h.jumpCount == 0)
    }
}

@Suite struct GenericIMUTests {
    private func packet(quaternion: Bool) -> Data {
        var d = Data([1, quaternion ? 1 : 0, 2, 0])
        func add(_ v: Int) { d.append(UInt8(truncatingIfNeeded: v)); d.append(UInt8(truncatingIfNeeded: v >> 8)) }
        add(0x4240); add(0x000F) // 1,000,000 µs
        add(10_000)
        for _ in 0..<2 {
            add(160); add(-1600); add(0)
            add(0); add(0); add(2048)
            if quaternion { add(16384); add(0); add(0); add(0) }
        }
        return d
    }

    @Test func parsesDocumentedLayout() throws {
        let r = try SwingwrightGenericIMU().parse(packet(quaternion: false))
        #expect(r.count == 2)
        #expect(abs(r[0].timestamp - 1) < 1e-9 && abs(r[1].timestamp - 1.01) < 1e-9)
        #expect(abs(r[0].rotationRate.x - 10 * .pi / 180) < 1e-9 && abs(r[0].rotationRate.y + 100 * .pi / 180) < 1e-9)
        #expect(r[0].specificForce == [0, 0, 1] && r[0].attitude == nil)
        #expect(try SwingwrightGenericIMU().parse(packet(quaternion: true))[1].attitude == .identity)
    }

    @Test func rejectsMalformedPackets() {
        let imu = SwingwrightGenericIMU()
        for bad in [Data(), Data([1, 0, 0, 0, 0, 0, 0, 0, 0, 0]), Data([2]) + packet(quaternion: false).dropFirst(), packet(quaternion: true).dropLast()] {
            #expect(throws: (any Error).self) { try imu.parse(bad) }
        }
        var stuck = packet(quaternion: false)
        stuck[8] = 0; stuck[9] = 0
        var notARotation = packet(quaternion: true)
        notARotation[22] = 0; notARotation[23] = 0
        #expect(throws: (any Error).self) { try imu.parse(stuck) }
        #expect(throws: (any Error).self) { try imu.parse(notARotation) }
        #expect(imu.startCommand == Data([1, 100, 0]) && imu.stopCommand == Data([0]))
    }

    @Test func onlyARunOfDamagedPacketsIsAFailure() {
        var health = PacketHealth()
        for i in 0..<100 { health.record(isReadable: i % 5 != 0) }
        #expect(!health.hasFailed && health.malformed == 20 && health.received == 100)
        for _ in 0..<PacketHealth.limit { health.record(isReadable: false) }
        #expect(health.hasFailed)
        health.record(isReadable: true)
        #expect(!health.hasFailed)
    }

    @Test func remembersSensors() throws {
        let name = "SwingSensorsTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = RememberedIMUStore(defaults: defaults)
        #expect(store.load().isEmpty)
        let imu = RememberedIMU(id: UUID(), name: "Arm", adapterID: "x", arm: .externalLeadArm)
        store.save([.externalLeadArm: imu])
        #expect(store.load() == [.externalLeadArm: imu])
    }
}
