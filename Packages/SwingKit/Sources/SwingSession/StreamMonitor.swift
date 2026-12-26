import Foundation
import SwingCore

/// Counts what each sensor delivers. Feeds the diagnostics screen only; analysis never depends on it.
struct StreamMonitor {
    private(set) var streams: [SensorSource: StreamDiagnostics] = [:]
    private var intervals: [SensorSource: TimeInterval] = [:]

    mutating func receive(_ batch: MotionBatch, offset: ClockOffset, now: TimeInterval) {
        var s = streams[batch.source] ?? StreamDiagnostics(source: batch.source)
        s.batchCount += 1
        s.clockOffset = offset
        var last = s.lastSampleTime
        for sample in batch.samples where sample.timestamp.isFinite {
            s.sampleCount += 1
            guard let previous = last else { last = sample.timestamp; continue }
            let gap = sample.timestamp - previous
            guard gap > 0 else { s.outOfOrderSamples += 1; continue }
            last = sample.timestamp
            s.largestGap = max(s.largestGap, gap)
            if let usual = intervals[batch.source], gap > 2.5 * usual {
                s.missingSamples += Int(min(1e6, (gap / usual).rounded())) - 1
            } else {
                intervals[batch.source] = intervals[batch.source].map { $0 + 0.02 * (gap - $0) } ?? gap
            }
        }
        s.lastSampleTime = last
        s.latency = last.map { now - $0 }
        s.sampleRate = intervals[batch.source].map { 1 / $0 }
        streams[batch.source] = s
    }

    /// The silence of a pause is not a gap.
    mutating func resume() { for key in streams.keys { streams[key]?.lastSampleTime = nil } }
}
