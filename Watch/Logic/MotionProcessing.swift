import Foundation
import SwingCore
import simd

/// Conversion of Core Motion values into SwingCore's conventions.
enum MotionConversion {
    /// `CMAttitude.quaternion` already rotates device → reference with Z up (Core Motion's
    /// `rotationMatrix` is the opposite, reference → device), so components map one to one.
    /// Core Motion acceleration and gravity are in g and timestamps in seconds since boot, as SwingCore expects.
    static func attitude(x: Double, y: Double, z: Double, w: Double) -> Quaternion {
        Quaternion(w: w, x: x, y: y, z: z).normalized
    }

    /// Distance between the rotated gravity vector and straight down: about 0 when the attitude
    /// convention holds, up to 2 when it does not.
    static func gravityResidual(attitude: Quaternion, gravity: Vector3) -> Double {
        let length = simd_length(gravity)
        guard length > 0.1 else { return 0 }
        return simd_distance(attitude.act(gravity / length), Vector3(0, 0, -1))
    }
}

/// Reduces a high-rate stream to a target rate by averaging whole groups of samples.
///
/// Apple's batched stream runs at 200 Hz. Averaging pairs gives 100 Hz: it halves radio time, storage and
/// battery on long range sessions, stays far above wrist-motion bandwidth, and acts as a mild anti-alias filter.
struct SampleDecimator: Sendable {
    let factor: Int
    private var group: [MotionSample] = []

    init(inputRate: Double, targetRate: Double = 100) {
        factor = max(1, Int((inputRate / targetRate).rounded(.down)))
    }

    mutating func process(_ samples: [MotionSample]) -> [MotionSample] {
        guard factor > 1 else { return samples }
        var output: [MotionSample] = []
        output.reserveCapacity(samples.count / factor + 1)
        for sample in samples {
            // Never average across a dropout.
            if let last = group.last, !(0...0.05).contains(sample.timestamp - last.timestamp) { group.removeAll() }
            group.append(sample)
            if group.count == factor {
                output.append(Self.average(group))
                group.removeAll(keepingCapacity: true)
            }
        }
        return output
    }

    mutating func reset() { group.removeAll() }

    private static func average(_ group: [MotionSample]) -> MotionSample {
        let n = Double(group.count)
        var sum = MotionSample(timestamp: 0, attitude: .identity, rotationRate: .zero, userAcceleration: .zero, gravity: .zero)
        let reference = group[0].attitude
        var q = SIMD4<Double>.zero
        for s in group {
            sum.timestamp += s.timestamp / n
            sum.rotationRate += s.rotationRate / n
            sum.userAcceleration += s.userAcceleration / n
            sum.gravity += s.gravity / n
            let v = SIMD4(s.attitude.w, s.attitude.x, s.attitude.y, s.attitude.z)
            // q and -q are the same rotation; keep one hemisphere before averaging.
            q += simd_dot(v, SIMD4(reference.w, reference.x, reference.y, reference.z)) < 0 ? -v : v
        }
        sum.attitude = Quaternion(w: q.x, x: q.y, y: q.z, z: q.w).normalized
        return sum
    }
}

/// The clock that motion timestamps use. Core Motion documents "seconds since boot" without saying whether
/// sleep counts, so the matching system clock is identified from the first live samples.
enum MonotonicClock: Sendable, CaseIterable {
    /// Stops while the device sleeps.
    case uptime
    /// Keeps counting while the device sleeps.
    case continuous

    func now() -> TimeInterval {
        let id = self == .uptime ? CLOCK_UPTIME_RAW : CLOCK_MONOTONIC_RAW
        return Double(clock_gettime_nsec_np(id)) / 1e9
    }

    /// The clock whose reading is closest to a just-delivered sample.
    static func matching(sampleTime: TimeInterval, uptime: TimeInterval, continuous: TimeInterval) -> MonotonicClock {
        abs(uptime - sampleTime) <= abs(continuous - sampleTime) ? .uptime : .continuous
    }
}

/// Groups samples into roughly half-second batches with increasing sequence numbers.
struct BatchAssembler: Sendable {
    let sessionID: UUID
    let isSimulated: Bool
    let batchDuration: TimeInterval
    /// Sequence number the next batch will get.
    private(set) var nextSequence: Int
    private var buffer: [MotionSample] = []
    private var lastTimestamp = -TimeInterval.infinity

    init(sessionID: UUID, firstSequence: Int = 0, isSimulated: Bool = false, batchDuration: TimeInterval = 0.5) {
        self.sessionID = sessionID
        self.isSimulated = isSimulated
        self.batchDuration = batchDuration
        nextSequence = firstSequence
    }

    /// Drops non-finite and out-of-order samples. `wallClockOffset` is wall-clock time minus monotonic time.
    mutating func append(_ samples: [MotionSample], wallClockOffset: TimeInterval) -> [MotionBatch] {
        var batches: [MotionBatch] = []
        for sample in samples where sample.timestamp.isFinite && sample.timestamp > lastTimestamp {
            if let first = buffer.first, sample.timestamp - first.timestamp >= batchDuration,
               let batch = flush(wallClockOffset: wallClockOffset) { batches.append(batch) }
            buffer.append(sample)
            lastTimestamp = sample.timestamp
        }
        return batches
    }

    mutating func flush(wallClockOffset: TimeInterval) -> MotionBatch? {
        guard !buffer.isEmpty else { return nil }
        defer { buffer.removeAll(keepingCapacity: true); nextSequence += 1 }
        return MotionBatch(sessionID: sessionID, source: .watch, sequence: nextSequence, samples: buffer,
                           wallClockOffset: wallClockOffset, isSimulated: isSimulated)
    }
}

/// Collects single samples into small groups. `CMMotionManager` calls back 100 times per second; handing over
/// ten at a time keeps an hour of recording from waking the processing chain 360,000 times.
struct SampleGrouper: Sendable {
    static let size = 10
    private var samples: [MotionSample] = []

    /// A full group, or nil while one is still filling.
    mutating func add(_ sample: MotionSample) -> [MotionSample]? {
        samples.append(sample)
        return samples.count >= Self.size ? drain() : nil
    }

    mutating func drain() -> [MotionSample] {
        defer { samples.removeAll(keepingCapacity: true) }
        return samples
    }
}

/// Notices that motion stopped arriving. Two silent checks in a row are needed, because the first check after the
/// app was suspended always finds an old delivery.
struct StallDetector: Sendable {
    let limit: TimeInterval
    private var silentChecks = 0

    init(limit: TimeInterval = 3) { self.limit = limit }

    /// `silence` is the time since the last delivery. True once per two silent checks.
    mutating func check(silence: TimeInterval) -> Bool {
        silentChecks = silence > limit ? silentChecks + 1 : 0
        guard silentChecks >= 2 else { return false }
        silentChecks = 0
        return true
    }
}

/// Observed sample rate over a sliding window.
struct RateMeter: Sendable {
    private var marks: [(time: TimeInterval, count: Int)] = []

    mutating func add(count: Int, endingAt time: TimeInterval) {
        marks.append((time, count))
        marks.removeAll { time - $0.time > 5 }
    }

    /// nil until there is enough data to be meaningful.
    var rate: Double? {
        guard let first = marks.first, let last = marks.last, last.time - first.time > 0.4 else { return nil }
        return Double(marks.dropFirst().reduce(0) { $0 + $1.count }) / (last.time - first.time)
    }

    mutating func reset() { marks.removeAll() }
}
