import Foundation
import SwingCore

/// Groups samples from an iPhone-side sensor into numbered batches on the iPhone clock.
struct SampleBatcher: Sendable {
    static let duration: TimeInterval = 0.25
    /// A sensor clock that moves by more than this between samples has restarted.
    static let clockStep: TimeInterval = 1

    let sessionID: UUID
    let source: SensorSource
    private var sequence = 0
    private var pending: [MotionSample] = []
    private var lastTimestamp: TimeInterval?
    private var previousBatchEnd: TimeInterval?
    /// nil when timestamps are known to be on the iPhone clock.
    private(set) var aligner: ArrivalClockAligner?
    private var mapper = MonotonicClockMapper()
    private(set) var attitude = AttitudeResolver()
    /// Only for sensors whose heading reference can change while they run.
    private(set) var heading: HeadingContinuity?
    /// Hz over recent batches.
    private(set) var observedRate: Double?
    /// Longest gap between consecutive samples since the stream (re)started.
    private(set) var largestGap: TimeInterval = 0

    init(sessionID: UUID, source: SensorSource, aligner: ArrivalClockAligner? = nil) {
        self.sessionID = sessionID; self.source = source; self.aligner = aligner
        heading = source == .headphones ? HeadingContinuity() : nil
    }

    /// Samples that do not advance in time are dropped, unless the sensor's clock restarted.
    mutating func append(_ sample: MotionSample, arrival: TimeInterval) -> MotionBatch? {
        guard sample.isFinite else { return nil }
        if hasRestartedClock(sample.timestamp, arrival: arrival) {
            let earlier = discontinuity(clockRestarted: true)
            // One sample cannot complete a batch.
            _ = append(sample, arrival: arrival)
            return earlier
        }
        if let lastTimestamp {
            guard sample.timestamp > lastTimestamp else { return nil }
            largestGap = max(largestGap, sample.timestamp - lastTimestamp)
        }
        lastTimestamp = sample.timestamp
        aligner?.observe(timestamp: sample.timestamp, arrival: arrival)
        var sample = sample
        sample.attitude = attitude.resolve(sample.attitude, gravity: sample.gravity)
        if let continuous = heading?.process(sample) { sample = continuous }
        pending.append(sample)
        guard let first = pending.first, sample.timestamp - first.timestamp >= Self.duration - 0.005 else { return nil }
        return flush()
    }

    /// Possible only for sensors with their own clock.
    private func hasRestartedClock(_ timestamp: TimeInterval, arrival: TimeInterval) -> Bool {
        guard let aligner, let lastTimestamp, let shortest = aligner.minimumDelay else { return false }
        return timestamp < lastTimestamp - Self.clockStep || arrival - timestamp < shortest - Self.clockStep
    }

    mutating func flush() -> MotionBatch? {
        guard let last = pending.last else { return nil }
        if let previousBatchEnd, last.timestamp > previousBatchEnd {
            let rate = Double(pending.count) / (last.timestamp - previousBatchEnd)
            observedRate = observedRate.map { $0 + 0.3 * (rate - $0) } ?? rate
        }
        previousBatchEnd = last.timestamp
        let samples: [MotionSample]
        if let offset = aligner?.offset?.offset {
            samples = pending.map { var s = $0; s.timestamp = mapper.map(s.timestamp, offset: offset); return s }
        } else {
            samples = pending
        }
        pending = []
        defer { sequence += 1 }
        return MotionBatch(sessionID: sessionID, source: source, sequence: sequence, samples: samples)
    }

    /// Call after a pause or reconnect; returns what was collected before it. A reconnected device may
    /// have restarted its clock.
    mutating func discontinuity(clockRestarted: Bool) -> MotionBatch? {
        let earlier = flush()
        previousBatchEnd = nil
        largestGap = 0
        if clockRestarted || aligner != nil {
            lastTimestamp = nil
            aligner?.reset()
            heading?.reset()
            mapper.deviceClockRestarted()
        }
        return earlier
    }
}

/// Thread-safe batching, broadcasting and status shared by all iPhone-side sources.
final class LocalMotionStream: @unchecked Sendable {
    private let lock = NSLock()
    private var batcher: SampleBatcher?
    private var isPaused = false
    private var lastArrival: TimeInterval?
    private var statusValue: DeviceStatus
    private let alignment: ArrivalClockAligner.Configuration?
    let batches = Broadcaster<MotionBatch>()
    let status: Broadcaster<DeviceStatus>

    init(status: DeviceStatus, alignment: ArrivalClockAligner.Configuration? = nil) {
        statusValue = status
        self.alignment = alignment
        self.status = Broadcaster(replaysLatest: true, initial: status)
    }

    var currentStatus: DeviceStatus { lock.withLock { statusValue } }
    var isActive: Bool { lock.withLock { batcher != nil } }
    var isCollecting: Bool { lock.withLock { batcher != nil && !isPaused } }
    var clockOffset: ClockOffset { lock.withLock { batcher?.aligner?.offset ?? .zero } }

    /// Figures for the diagnostics screen; nil while nothing is being recorded.
    var figures: SampleBatcher? { lock.withLock { batcher } }

    /// Seconds since the newest sample, or since collection began.
    func silence(now: TimeInterval) -> TimeInterval { lock.withLock { lastArrival.map { now - $0 } ?? 0 } }

    func begin(sessionID: UUID) {
        lock.withLock {
            batcher = SampleBatcher(sessionID: sessionID, source: statusValue.source,
                                    aligner: alignment.map { ArrivalClockAligner(configuration: $0) })
            isPaused = false
            lastArrival = uptime()
        }
    }

    /// Returns the batch completed by this sample, already broadcast.
    @discardableResult
    func append(_ sample: MotionSample, arrival: TimeInterval) -> (batch: MotionBatch, state: SampleBatcher)? {
        lock.withLock {
            guard !isPaused, var b = batcher else { return nil }
            batcher = nil // avoids copying the pending samples
            let batch = b.append(sample, arrival: arrival)
            batcher = b
            lastArrival = arrival
            guard let batch else { return nil }
            batches.send(batch)
            return (batch, b)
        }
    }

    func pause() {
        lock.withLock {
            if let batch = batcher?.flush() { batches.send(batch) }
            isPaused = true
        }
    }

    func resume() {
        lock.withLock {
            if let batch = batcher?.discontinuity(clockRestarted: false) { batches.send(batch) }
            isPaused = false
            lastArrival = uptime()
        }
    }

    func reconnected() {
        lock.withLock {
            if let batch = batcher?.discontinuity(clockRestarted: true) { batches.send(batch) }
            lastArrival = uptime()
        }
    }

    func end() {
        lock.withLock {
            if let batch = batcher?.flush() { batches.send(batch) }
            batcher = nil
            isPaused = false
            lastArrival = nil
        }
    }

    /// Publishes only real changes.
    func updateStatus(_ change: (inout DeviceStatus) -> Void) {
        lock.withLock {
            var next = statusValue
            change(&next)
            guard next != statusValue else { return }
            statusValue = next
            status.send(next)
        }
    }
}

extension MotionSample {
    var isFinite: Bool {
        timestamp.isFinite && [attitude.w, attitude.x, attitude.y, attitude.z].allSatisfy(\.isFinite)
            && [rotationRate, userAcceleration, gravity].allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
    }
}

extension DiagnosticItem {
    static func yesNo(_ label: String, _ value: Bool) -> DiagnosticItem { .init(label, value ? "Yes" : "No") }
    static func ago(_ label: String, _ time: TimeInterval?, now: TimeInterval = uptime()) -> DiagnosticItem {
        .init(label, time.map { String(format: "%.1f s ago", max(0, now - $0)) } ?? "Never")
    }
    static func milliseconds(_ label: String, _ seconds: TimeInterval) -> DiagnosticItem {
        .init(label, String(format: "%.1f ms", seconds * 1000))
    }
}

extension LocalMotionStream {
    /// Lines every iPhone-side source shows.
    var diagnosticItems: [DiagnosticItem] {
        var items = [DiagnosticItem("State", currentStatus.state.displayName)]
        guard let figures else { return items }
        if let rate = figures.observedRate { items.append(.init("Measured rate", String(format: "%.1f Hz", rate))) }
        items.append(.init("Newest sample", String(format: "%.1f s ago", silence(now: uptime()))))
        items.append(.milliseconds("Longest gap", figures.largestGap))
        if let aligner = figures.aligner, let offset = aligner.offset {
            items.append(.init("Sensor clock", aligner.sharesPhoneClock == true ? "Same as iPhone" : "Its own"))
            items.append(.milliseconds("Timing uncertainty", offset.uncertainty))
        }
        items.append(.init("Agrees with gravity", figures.attitude.isBadFit ? "No" : "Yes"))
        if figures.attitude.convention == .referenceToDevice { items.append(.init("Attitude direction", "Inverted by the app")) }
        if let heading = figures.heading { items.append(.init("Heading jumps corrected", "\(heading.jumpCount)")) }
        return items
    }
}
