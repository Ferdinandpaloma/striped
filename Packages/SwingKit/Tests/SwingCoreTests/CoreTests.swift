import Foundation
import Testing
@testable import SwingCore

@Suite struct CoreTests {
    private func batch(_ n: Int, sequence: Int = 0) -> MotionBatch {
        MotionBatch(sessionID: UUID(), source: .watch, sequence: sequence, samples: (0..<n).map {
            MotionSample(timestamp: 100_000 + Double($0) / 100, attitude: Quaternion(angle: 0.5, axis: [0, 1, 0]),
                         rotationRate: [1, 2, 3], userAcceleration: [0.5, 0, 0], gravity: [0, 0, -1])
        })
    }

    @Test func codecRoundTrip() throws {
        let original = batch(50, sequence: 7)
        guard case .batch(let decoded) = try LinkEnvelope.decode(LinkEnvelope.batch(original).encode()) else {
            Issue.record("wrong envelope"); return
        }
        #expect(decoded.sequence == 7 && decoded.samples.count == 50)
        #expect(decoded.samples.map(\.timestamp) == original.samples.map(\.timestamp))
        #expect(decoded.samples[3].attitude.angle(to: original.samples[3].attitude) < 1e-3)
    }

    @Test func codecDropsTruncatedTail() throws {
        let data = try MotionCodec.encode(batch(10)) + MotionCodec.encode(batch(10)).dropLast(5)
        #expect(MotionCodec.decodeAll(data).count == 1)
        #expect(throws: (any Error).self) { try MotionCodec.decode(Data([1, 2, 3])) }
    }

    @Test func twistIsSignedAndWrapped() {
        #expect(abs(Quaternion(angle: -0.7, axis: [0, 0, 1]).twist(about: [0, 0, 1]) + 0.7) < 1e-9)
        #expect(abs(Quaternion(angle: 1, axis: [1, 0, 0]).twist(about: [0, 0, 1])) < 1e-9)
    }

    @Test func tempoAndStatistics() {
        let t = SwingTimeline(address: 0, takeaway: 1, backswing: 1.1, top: 1.75, transition: 1.76, downswing: 1.8,
                              impact: 2, followThrough: 2.01, finish: 2.6)
        #expect(t.isOrdered)
        #expect(abs(t.tempoRatio! - 3) < 1e-9)
        #expect(t.phase(at: 1.5) == .backswing)
        #expect(MetricStatistics([]) == nil)
        #expect(MetricStatistics([3, 3, 3])?.consistency == 100)
    }

    @Test func settingsRoundTrip() throws {
        var s = UserSettings()
        s.targets[.driver] = SwingTargets(tempoRatio: 3.2, backswingDuration: 0.9)
        #expect(try JSONDecoder().decode(UserSettings.self, from: JSONEncoder().encode(s)) == s)
    }
}
