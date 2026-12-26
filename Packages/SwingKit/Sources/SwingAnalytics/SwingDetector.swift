import Foundation
import simd
import SwingCore

/// Streaming swing detector for one sensor. Causal, bounded memory, constant work per sample.
///
/// A light filter splits the rotation rate into lobes (stretches of rotation in one direction). Each lobe
/// fast enough to be a downswing is handed to `SwingSegmenter`, which looks back for the matching
/// backswing. The result is held for `settleDuration`, during which vigorous motion in any
/// direction identifies repetitive movement and discards it.
///
/// Movements that go back and through like a swing but fail a check are reported by `takeEvents()`, one per stretch
/// of movement: walking gives one event, not one per step. Values and limits are in the units of
/// `DetectorConfiguration`. Accepted swings are returned by `process(_:)` and not repeated as events.
public struct SwingDetector: SwingDetecting {
    public let source: SensorSource
    public let configuration: DetectorConfiguration
    public private(set) var currentPhase: SwingPhase?

    private var buffer: [FrameSample] = []
    private var lastSeen: TimeInterval?
    private var filtered = Vector3.zero
    private var stillSince: TimeInterval?
    private var bias = BiasTracker()
    private var lobe: Lobe?
    private var previousLobe: Lobe?
    private var pending: (swing: DetectedSwing, peak: Double, until: TimeInterval)?
    private var blockedUntil = -Double.infinity
    private var phaseEnds: TimeInterval?
    private var events: [DetectionEvent] = []
    /// A rejection was already reported since the sensor was last still.
    private var hasReported = false
    /// Events kept when nobody collects them; the oldest go first.
    static let maximumEvents = 64

    /// Gyro offset learned in half-second blocks of stillness. A block counts only once the next one is also
    /// still, so the slow start of a takeaway is never mistaken for bias.
    private struct BiasTracker {
        var value = Vector3.zero
        private var sum = Vector3.zero, count = 0.0, start = 0.0
        private var candidate: Vector3?

        mutating func update(_ rate: Vector3, now: TimeInterval, isStill: Bool, limit: Double) {
            guard isStill else { candidate = nil; count = 0; sum = .zero; return }
            if count == 0 { start = now }
            sum += rate
            count += 1
            guard now - start >= 0.5 else { return }
            if let candidate, simd_length(candidate) < limit { value += 0.7 * (candidate - value) }
            candidate = sum / count
            count = 0
            sum = .zero
        }
    }

    private struct Lobe {
        var start: TimeInterval
        var end: TimeInterval
        var peak: Vector3
        var peakTime: TimeInterval
        var rotation: Double
        var magnitude: Double
    }

    public init(source: SensorSource, configuration: DetectorConfiguration) {
        self.source = source
        self.configuration = configuration
    }

    public init(source: SensorSource, stroke: StrokeType, sensitivity: Double) {
        self.init(source: source, configuration: .init(source: source, stroke: stroke, sensitivity: sensitivity))
    }

    /// Samples currently held for look-back.
    public var bufferedSampleCount: Int { buffer.count }

    /// Forgets all movement. Decisions already made stay available.
    public mutating func reset() {
        let decisions = events
        self = SwingDetector(source: source, configuration: configuration)
        events = decisions
    }

    public mutating func takeEvents() -> [DetectionEvent] {
        defer { events = [] }
        return events
    }

    private mutating func report(_ rejection: Rejection) {
        guard !hasReported else { return }
        hasReported = true
        if events.count >= Self.maximumEvents { events.removeFirst() }
        events.append(DetectionEvent(time: rejection.time, source: source, kind: .rejected, reason: rejection.reason.rawValue,
                                     value: rejection.value, limit: rejection.limit))
    }

    public mutating func process(_ sample: MotionSample) -> DetectedSwing? {
        let c = configuration
        guard c.isEnabled, Signal.isValid(sample) else { return nil }
        let now = sample.timestamp
        var elapsed = 0.01
        if let last = lastSeen {
            // A large step back means the clock was re-based; a small one is a late or repeated sample.
            if now < last - 1 { reset() }
            else if now - last < c.minimumSampleInterval { return nil }
            else if now - last > c.maximumGap {
                let held = pending?.swing
                if held == nil, let lobe, let back = previousLobe, isDownswing(lobe, after: back),
                   lobe.magnitude > 0.5 * c.minimumPeakRate {
                    report(Rejection(reason: .gap, time: last, value: now - last, limit: c.maximumGap))
                }
                reset()
                if let held { lastSeen = now; blockedUntil = held.timeline.finish; return held }
            } else { elapsed = now - last }
        }
        lastSeen = now

        let q = sample.attitude.normalized
        bias.update(sample.rotationRate, now: now, isStill: stillSince != nil, limit: c.maximumBias)
        let rate = q.act(sample.rotationRate - bias.value)
        append(FrameSample(time: now, rate: rate, acceleration: q.act(sample.userAcceleration)))

        // One-pole live filter; only used for lobe splitting and display.
        let alpha = 1 - exp(-2 * .pi * c.cutoff * elapsed)
        filtered += alpha * ((c.usesHipRotation ? Vector3(0, 0, rate.z) : rate) - filtered)
        let speed = simd_length(filtered)
        stillSince = speed < c.stillRate ? stillSince ?? now : nil
        if let stillSince, now - stillSince > 0.25 { hasReported = false }

        updateLobe(now: now, elapsed: elapsed, speed: speed)
        updatePhase(now: now, speed: speed)

        guard let held = pending else { return nil }
        if now > held.swing.timeline.finish + 0.05, speed > c.maximumSettleFraction * held.peak {
            pending = nil
            report(Rejection(reason: .settle, time: held.swing.timeline.impact, value: speed / held.peak, limit: c.maximumSettleFraction))
            return nil
        }
        guard now >= held.until else { return nil }
        pending = nil
        blockedUntil = held.swing.timeline.finish
        return held.swing
    }

    private mutating func append(_ sample: FrameSample) {
        buffer.append(sample)
        // Drop in one-second blocks so removal cost is amortized.
        if let first = buffer.first, sample.time - first.time > configuration.bufferDuration + 1 {
            let cutoff = sample.time - configuration.bufferDuration
            buffer.removeFirst(buffer.firstIndex { $0.time >= cutoff } ?? buffer.count)
        }
    }

    private mutating func updateLobe(now: TimeInterval, elapsed: TimeInterval, speed: Double) {
        let c = configuration
        guard var current = lobe else {
            if speed > max(c.stillRate, 0.1 * c.minimumPeakRate) {
                lobe = Lobe(start: now, end: now, peak: filtered, peakTime: now, rotation: 0, magnitude: speed)
            }
            return
        }
        if speed > current.magnitude {
            current.peak = filtered; current.peakTime = now; current.magnitude = speed
        }
        let along = simd_dot(filtered, current.peak) / current.magnitude
        current.rotation += max(0, along) * elapsed
        current.end = now
        let expired = now - current.peakTime > c.maximumFollowThrough
        guard along < 0.1 * current.magnitude || expired else { lobe = current; return }

        lobe = nil
        previousLobe = current
        // The live filter lowers short peaks slightly, so pre-screen a little below the real limit.
        guard current.magnitude >= 0.8 * c.minimumPeakRate, pending == nil else { return }
        switch SwingSegmenter(configuration: c).segment(buffer, lobe: current.start - 0.1...current.end, earliest: blockedUntil) {
        case .swing(let timeline, let confidence):
            pending = (DetectedSwing(source: source, timeline: timeline, confidence: confidence),
                       current.magnitude, max(now, timeline.finish) + c.settleDuration)
        case .rejected(let rejection): report(rejection)
        case .nothing: break
        }
    }

    /// `lobe` reverses a backswing-sized movement that ended just before.
    private func isDownswing(_ lobe: Lobe, after back: Lobe) -> Bool {
        lobe.start - back.end < 0.5 && back.rotation >= 0.7 * configuration.minimumBackswingRotation
            && simd_dot(lobe.peak, back.peak) < 0
    }

    /// Best live guess for display. The emitted timeline is computed separately.
    private mutating func updatePhase(now: TimeInterval, speed: Double) {
        let c = configuration, minimum = c.minimumBackswingRotation
        if pending != nil {
            currentPhase = .finish
            phaseEnds = now + 0.7
            return
        }
        if let end = phaseEnds {
            if now < end { return }
            phaseEnds = nil
            currentPhase = nil
        }
        if let stillSince, now - stillSince > 0.25 {
            currentPhase = .address
        } else if let lobe {
            if let back = previousLobe, now - back.end < c.backswingDuration.upperBound, isDownswing(lobe, after: back) {
                if lobe.magnitude < 0.3 * c.minimumPeakRate {
                    currentPhase = .transition
                } else if speed > 0.95 * lobe.magnitude {
                    currentPhase = .downswing
                } else {
                    currentPhase = speed > 0.8 * lobe.magnitude ? .impact : .followThrough
                }
            } else if currentPhase == .address || currentPhase == .takeaway || currentPhase == .backswing {
                currentPhase = lobe.rotation < 0.3 * minimum ? .takeaway : .backswing
            }
        } else if let back = previousLobe, back.end == now, back.rotation >= 0.7 * minimum, currentPhase == .backswing {
            currentPhase = .top
        } else if stillSince == nil, let back = previousLobe, now - back.end > 1 {
            currentPhase = nil
        }
    }
}
