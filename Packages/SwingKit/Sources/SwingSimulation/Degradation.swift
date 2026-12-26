import Foundation
import SwingCore

/// Transport and sensor faults applied to a clean capture.
public enum Degradation: Sendable, Hashable {
    /// Random loss of a fraction (0...1) of samples.
    case droppedSamples(SensorSource, fraction: Double)
    /// No data inside the window.
    case disconnection(SensorSource, ClosedRange<TimeInterval>)
    /// Device clock error: `offset` seconds at the first sample, growing by `driftPPM`.
    case clockError(SensorSource, offset: TimeInterval, driftPPM: Double)
    /// The device clock is corrected by `by` seconds at `at`, forward or back.
    case clockStep(SensorSource, at: TimeInterval, by: TimeInterval)
    /// Random repetition of a fraction (0...1) of samples, each right after the original.
    case duplicatedSamples(SensorSource, fraction: Double)
    /// Timestamp noise, seconds RMS. Order is preserved.
    case timestampJitter(SensorSource, TimeInterval)
}

extension MotionCapture {
    public func applying(_ degradations: [Degradation], seed: UInt64 = 1) -> MotionCapture {
        var random = SeededGenerator(seed: seed), result = self
        for degradation in degradations {
            switch degradation {
            case .droppedSamples(let source, let fraction):
                result.streams[source]?.removeAll { _ in random.unit() < fraction }
            case .disconnection(let source, let window):
                result.streams[source]?.removeAll { window.contains($0.timestamp) }
            case .clockError(let source, let offset, let ppm):
                guard let start = result[source].first?.timestamp else { continue }
                result.streams[source] = result[source].map {
                    var s = $0
                    s.timestamp += offset + ($0.timestamp - start) * ppm * 1e-6
                    return s
                }
            case .clockStep(let source, let time, let step):
                result.streams[source] = result[source].map {
                    var s = $0
                    if s.timestamp >= time { s.timestamp += step }
                    return s
                }
            case .duplicatedSamples(let source, let fraction):
                result.streams[source] = result[source].flatMap { random.unit() < fraction ? [$0, $0] : [$0] }
            case .timestampJitter(let source, let sigma):
                let samples = result[source]
                let times = samples.map { $0.timestamp + sigma * random.gaussian() }.sorted()
                result.streams[source] = zip(samples, times).map { var s = $0; s.timestamp = $1; return s }
            }
        }
        return result
    }

    /// Splits into batches as a live source would deliver them, interleaved in arrival order.
    public func batches(sessionID: UUID, interval: TimeInterval = 0.2, isSimulated: Bool = true) -> [MotionBatch] {
        guard interval > 0, let start = streams.values.compactMap({ $0.first?.timestamp }).min() else { return [] }
        var result: [(slot: Int, batch: MotionBatch)] = []
        for source in SensorSource.allCases {
            let groups = Dictionary(grouping: self[source]) { Int(($0.timestamp - start) / interval) }
            for (sequence, slot) in groups.keys.sorted().enumerated() {
                result.append((slot, MotionBatch(sessionID: sessionID, source: source, sequence: sequence,
                                                 samples: groups[slot]!, isSimulated: isSimulated)))
            }
        }
        // Stable order: slot, then source declaration order.
        return result.enumerated().sorted { ($0.element.slot, $0.offset) < ($1.element.slot, $1.offset) }.map(\.element.batch)
    }
}

extension Array where Element == MotionBatch {
    /// Repeats a fraction of batches later in the stream and moves another fraction up to `maxDelay` places back.
    public func scrambled(duplicates: Double = 0, reordered: Double = 0, maxDelay: Int = 3, seed: UInt64 = 1) -> [MotionBatch] {
        var random = SeededGenerator(seed: seed)
        var keyed: [(key: Double, batch: MotionBatch)] = []
        for (i, batch) in enumerated() {
            func late() -> Double { Double(i) + 0.5 + Double(1 + Int(random.unit() * Double(Swift.max(1, maxDelay)))) }
            keyed.append((random.unit() < reordered ? late() : Double(i), batch))
            if random.unit() < duplicates { keyed.append((late(), batch)) }
        }
        return keyed.enumerated().sorted { ($0.element.key, $0.offset) < ($1.element.key, $1.offset) }.map(\.element.batch)
    }

    /// Holds back what `source` recorded during `outage` and delivers it in order once data from `outage`'s end arrives.
    public func delayed(_ source: SensorSource, during outage: ClosedRange<TimeInterval>) -> [MotionBatch] {
        func isHeld(_ batch: MotionBatch) -> Bool {
            batch.source == source && batch.samples.first.map { outage.contains($0.timestamp) } == true
        }
        let held = filter(isHeld)
        var rest = filter { !isHeld($0) }
        let end = rest.firstIndex { ($0.samples.first?.timestamp ?? -.infinity) > outage.upperBound } ?? rest.count
        rest.insert(contentsOf: held, at: end)
        return rest
    }
}
