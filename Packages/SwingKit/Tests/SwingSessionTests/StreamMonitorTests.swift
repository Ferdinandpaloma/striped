import SwingCore
import Testing
@testable import SwingSession

@Suite struct StreamMonitorTests {
    private func batch(_ times: [Double]) -> MotionBatch {
        MotionBatch(sessionID: .init(), source: .watch, sequence: 0, samples: times.map {
            MotionSample(timestamp: $0, attitude: .identity, rotationRate: .zero, userAcceleration: .zero, gravity: [0, 0, -1])
        })
    }

    @Test func countsGapsRepeatsAndLatency() {
        var m = StreamMonitor()
        m.receive(batch((0..<100).map { Double($0) * 0.01 }), offset: .zero, now: 1.2)
        m.receive(batch([0.5, 1.09, 1.10]), offset: .zero, now: 1.4) // one repeat, then nine samples missing
        let s = m.streams[.watch]!
        #expect(s.sampleCount == 103 && s.batchCount == 2 && s.outOfOrderSamples == 1 && s.missingSamples == 9)
        #expect(abs(s.largestGap - 0.1) < 1e-9 && abs(s.latency! - 0.3) < 1e-9 && abs(s.sampleRate! - 100) < 1)
        m.resume()
        m.receive(batch([60, 60.01]), offset: .zero, now: 61)
        #expect(m.streams[.watch]?.missingSamples == 9)
    }
}
