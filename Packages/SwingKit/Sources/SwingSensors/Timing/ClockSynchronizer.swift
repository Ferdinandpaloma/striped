import Foundation
import SwingCore

/// Estimates `phoneTime = deviceTime + offset` from ping/pong round trips.
///
/// Each round trip bounds the true offset to ± half its duration, so the fastest exchanges are the most
/// trustworthy. The best one per time bucket is kept, and its bound widens with distance in time to cover
/// oscillator drift. That keeps old, very good exchanges from being trusted forever.
public struct ClockSynchronizer: Codable, Sendable, Hashable {
    public struct Configuration: Codable, Sendable, Hashable {
        /// Round trips slower than this carry no useful timing information.
        public var maximumRoundTrip: TimeInterval = 2
        public var bucketDuration: TimeInterval = 30
        /// Worst-case relative drift of two consumer oscillators.
        public var driftBound = 50e-6
        /// Remaining drift error when interpolating between two exchanges.
        public var interpolatedDriftBound = 10e-6
        /// Disagreement beyond both error bounds that means a clock stepped (for example, a device slept).
        public var stepMargin: TimeInterval = 0.02
        /// 240 buckets of 30 s cover two hours.
        public var maximumPoints = 240
        public init() {}
    }

    struct Point: Codable, Sendable, Hashable {
        var deviceTime, offset, uncertainty: TimeInterval
    }

    public var configuration: Configuration
    private(set) var points: [Point] = []

    public init(configuration: Configuration = .init()) { self.configuration = configuration }

    public var isSynchronized: Bool { !points.isEmpty }

    public mutating func reset() { points = [] }

    /// - Parameters:
    ///   - sent: phone time when the ping left
    ///   - received: phone time when the pong arrived
    ///   - deviceTime: device time when it answered
    /// - Returns: false when the exchange was rejected.
    @discardableResult
    public mutating func addRoundTrip(sent: TimeInterval, received: TimeInterval, deviceTime: TimeInterval) -> Bool {
        let roundTrip = received - sent
        guard roundTrip >= 0, roundTrip <= configuration.maximumRoundTrip, deviceTime.isFinite else { return false }
        let point = Point(deviceTime: deviceTime, offset: (sent + received) / 2 - deviceTime, uncertainty: roundTrip / 2)
        if let expected = offset(at: deviceTime),
           abs(expected.offset - point.offset) > expected.uncertainty + point.uncertainty + configuration.stepMargin {
            points = []
        }
        let bucket = (deviceTime / configuration.bucketDuration).rounded(.down)
        if let i = points.firstIndex(where: { ($0.deviceTime / configuration.bucketDuration).rounded(.down) == bucket }) {
            if point.uncertainty < points[i].uncertainty { points[i] = point }
        } else {
            points.append(point)
        }
        points.sort { $0.deviceTime < $1.deviceTime }
        if points.count > configuration.maximumPoints { points.removeFirst(points.count - configuration.maximumPoints) }
        return true
    }

    /// The tightest estimate for a device timestamp, or nil before the first exchange.
    public func offset(at deviceTime: TimeInterval) -> ClockOffset? {
        func bound(_ p: Point) -> TimeInterval { p.uncertainty + configuration.driftBound * abs(p.deviceTime - deviceTime) }
        let before = points.filter { $0.deviceTime <= deviceTime }.min { bound($0) < bound($1) }
        let after = points.filter { $0.deviceTime > deviceTime }.min { bound($0) < bound($1) }
        var candidates = [before, after].compactMap { $0 }.map { ClockOffset(offset: $0.offset, uncertainty: bound($0)) }
        if let before, let after {
            let f = (deviceTime - before.deviceTime) / (after.deviceTime - before.deviceTime)
            let nearest = min(deviceTime - before.deviceTime, after.deviceTime - deviceTime)
            candidates.append(ClockOffset(
                offset: before.offset + f * (after.offset - before.offset),
                uncertainty: before.uncertainty + f * (after.uncertainty - before.uncertainty)
                    + configuration.interpolatedDriftBound * nearest))
        }
        return candidates.min { $0.uncertainty < $1.uncertainty }
    }

    /// Time between a device timestamp and the closest exchange.
    func distance(to deviceTime: TimeInterval) -> TimeInterval {
        points.map { abs($0.deviceTime - deviceTime) }.min() ?? .infinity
    }

    /// Both devices keep their wall clocks on network time, so this is good to roughly a tenth of a second.
    public static func wallClockFallback(deviceWallOffset: TimeInterval, phoneWallOffset: TimeInterval) -> ClockOffset {
        ClockOffset(offset: deviceWallOffset - phoneWallOffset, uncertainty: 0.1)
    }
}

/// Applies a changing clock offset without ever letting output time run backwards.
///
/// Small corrections are blended in at 2% and larger ones at 5%, so they hardly distort tempo; large forward
/// corrections apply immediately. After a large backward step (the iPhone slept) output stays ahead for a long
/// time: durations within the stream stay right, and `error` says how far it is from the other sensors.
public struct MonotonicClockMapper: Sendable {
    static let smallCorrection = 0.05, smallRate = 0.02, largeRate = 0.05, forwardJump = 0.25
    private var applied: TimeInterval?
    private var lastInput: TimeInterval?
    public private(set) var lastOutput: TimeInterval?

    public init() {}

    /// Seconds between the offset in use and `offset`.
    public func error(from offset: TimeInterval) -> TimeInterval { applied.map { abs($0 - offset) } ?? 0 }

    /// Call when the device clock may have restarted. Output stays monotonic.
    public mutating func deviceClockRestarted() { applied = nil; lastInput = nil }

    /// `time` must not decrease between restarts.
    public mutating func map(_ time: TimeInterval, offset: TimeInterval) -> TimeInterval {
        var current = applied ?? offset
        if let lastInput {
            let delta = offset - current
            if delta > Self.forwardJump {
                current = offset
            } else {
                let limit = (abs(delta) < Self.smallCorrection ? Self.smallRate : Self.largeRate) * max(0, time - lastInput)
                current += min(limit, max(-limit, delta))
            }
        }
        applied = current
        lastInput = time
        var output = time + current
        if let lastOutput, output <= lastOutput { output = lastOutput + 1e-4 }
        lastOutput = output
        return output
    }
}

/// Aligns a one-way sensor stream (headphones, Bluetooth) whose clock may differ from the iPhone's.
///
/// With no return channel, the smallest observed `arrival − timestamp` is the clock offset plus the shortest
/// transport delay. That delay cannot be measured, so it is assumed and reported as uncertainty.
public struct ArrivalClockAligner: Sendable {
    public struct Configuration: Sendable {
        /// Typical shortest sensor-to-handler delay for the transport.
        public var nominalLatency: TimeInterval
        /// Arrival delays inside this range mean the timestamps are already on the iPhone clock.
        public var sharedClockDelay: ClosedRange<TimeInterval> = -0.005...1
        public var bucketDuration: TimeInterval = 10
        /// Older minima are dropped so slow drift is followed.
        public var bucketCount = 6
        public init(nominalLatency: TimeInterval) { self.nominalLatency = nominalLatency }
    }

    private var configuration: Configuration
    private var minima: [(bucket: Int, delay: TimeInterval)] = []

    public init(configuration: Configuration) { self.configuration = configuration }

    public mutating func reset() { minima = [] }

    public mutating func observe(timestamp: TimeInterval, arrival: TimeInterval) {
        let delay = arrival - timestamp
        let bucket = Int((arrival / configuration.bucketDuration).rounded(.down))
        if let last = minima.last, last.bucket == bucket {
            minima[minima.count - 1].delay = min(last.delay, delay)
        } else {
            minima.append((bucket, delay))
            if minima.count > configuration.bucketCount { minima.removeFirst() }
        }
    }

    var minimumDelay: TimeInterval? { minima.map(\.delay).min() }

    /// nil before any observation.
    public var sharesPhoneClock: Bool? { minimumDelay.map(configuration.sharedClockDelay.contains) }

    public var offset: ClockOffset? {
        guard let minimumDelay else { return nil }
        if configuration.sharedClockDelay.contains(minimumDelay) {
            // Whether the transport delay is already compensated is unknown, so it bounds the error.
            return ClockOffset(offset: 0, uncertainty: max(0.005, minimumDelay))
        }
        return ClockOffset(offset: minimumDelay - configuration.nominalLatency, uncertainty: configuration.nominalLatency)
    }
}

/// Undoes wrap-around of fixed-width device timestamps.
struct TimestampUnwrapper: Sendable {
    let period: TimeInterval
    private var base: TimeInterval = 0
    private var last: TimeInterval?

    init(period: TimeInterval) { self.period = period }

    mutating func unwrap(_ raw: TimeInterval) -> TimeInterval {
        if let last, raw < last - period / 2 { base += period }
        last = raw
        return base + raw
    }
}

func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
/// Wall-clock time minus monotonic time. Changes when the clock is set or the device sleeps.
func wallClockOffset() -> TimeInterval { Date().timeIntervalSince1970 - uptime() }
