import Foundation
import SwingCore

/// Restores sequence order, waiting a bounded time for missing batches.
public struct BatchReorderer: Sendable {
    public struct Configuration: Sendable {
        public var maximumWait: TimeInterval = 0.75
        public var maximumHeld = 16
        /// A stream first seen at or below this number is assumed to have an earlier batch still in flight.
        public var initialGapTolerance = 3
        public init() {}
    }

    private let configuration: Configuration
    private var expected: Int?
    private var held: [Int: MotionBatch] = [:]
    private var waitingSince: TimeInterval?
    private var lastEmittedTime: TimeInterval?

    public init(configuration: Configuration = .init()) { self.configuration = configuration }

    /// `late` is a batch whose turn already passed; it must not enter the live stream.
    public mutating func insert(_ batch: MotionBatch, now: TimeInterval) -> (ready: [MotionBatch], late: MotionBatch?) {
        let next = expected ?? (batch.sequence <= configuration.initialGapTolerance ? 0 : batch.sequence)
        expected = next
        if batch.sequence < next {
            guard let first = batch.samples.first?.timestamp, let lastEmittedTime, first > lastEmittedTime else { return ([], batch) }
            // Newer data with a lower number: the sender restarted its count.
            let earlier = drainAll()
            expected = batch.sequence
            held[batch.sequence] = batch
            return (earlier + drain(now: now), nil)
        }
        held[batch.sequence] = batch
        var ready = drain(now: now)
        if held.count > configuration.maximumHeld { ready += skipGap(now: now) }
        return (ready, nil)
    }

    /// Gives up on gaps older than the wait limit.
    public mutating func expire(now: TimeInterval) -> [MotionBatch] {
        guard let waitingSince, now - waitingSince >= configuration.maximumWait else { return [] }
        return skipGap(now: now)
    }

    /// Everything held, in order.
    public mutating func drainAll() -> [MotionBatch] {
        let rest = held.keys.sorted().compactMap { held[$0] }
        if let last = rest.last { expected = last.sequence + 1 }
        held = [:]
        waitingSince = nil
        note(rest)
        return rest
    }

    private mutating func skipGap(now: TimeInterval) -> [MotionBatch] {
        guard let lowest = held.keys.min() else { return [] }
        expected = lowest
        waitingSince = nil
        return drain(now: now)
    }

    private mutating func drain(now: TimeInterval) -> [MotionBatch] {
        var ready: [MotionBatch] = []
        while let next = expected, let batch = held.removeValue(forKey: next) {
            ready.append(batch)
            expected = next + 1
        }
        if held.isEmpty { waitingSince = nil } else if waitingSince == nil || !ready.isEmpty { waitingSince = now }
        note(ready)
        return ready
    }

    private mutating func note(_ batches: [MotionBatch]) {
        if let t = batches.last(where: { !$0.samples.isEmpty })?.samples.last?.timestamp { lastEmittedTime = t }
    }
}

/// Merged device-time ranges already received, used to drop data delivered twice.
struct TimeCoverage: Codable, Sendable, Hashable {
    /// Consecutive batches are one sample interval apart.
    private static let joinGap: TimeInterval = 0.05
    private(set) var ranges: [ClosedRange<TimeInterval>] = []

    func contains(_ batch: MotionBatch) -> Bool {
        guard let first = batch.samples.first?.timestamp, let last = batch.samples.last?.timestamp else { return true }
        return ranges.contains { $0.contains(first) && $0.contains(last) }
    }

    mutating func insert(_ batch: MotionBatch) {
        guard let first = batch.samples.first?.timestamp, let last = batch.samples.last?.timestamp, first <= last else { return }
        ranges.append(first...last)
        ranges.sort { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<TimeInterval>] = []
        for r in ranges {
            if let m = merged.last, r.lowerBound <= m.upperBound + Self.joinGap {
                merged[merged.count - 1] = m.lowerBound...max(m.upperBound, r.upperBound)
            } else { merged.append(r) }
        }
        ranges = merged
    }
}
