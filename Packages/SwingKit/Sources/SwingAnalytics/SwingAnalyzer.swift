import Foundation
import simd
import SwingCore

/// Turns a detected swing and its sensor capture into metrics.
///
/// Definitions:
/// - *Forearm rotation* is net roll about the sensor's X axis, with the arm swing in the hand plane removed.
///   On Apple Watch that axis runs along the forearm. Arm sensors must be worn with X along it too.
/// - *Forearm roll at impact* is the twist about the same axis between the address attitude and the attitude at
///   estimated impact, whatever the arm did in between. Positive = rolled closed for either hand. It says where the
///   forearm is, not the clubface: grip and wrist angles are not seen.
/// - *Through to back* is arm rotation from estimated impact to the finish over rotation from takeaway to the top.
/// - *Follow-through rotation* is arm rotation about the dominant swing axis and ignores mounting.
/// - *Hand plane angle* is the tilt from horizontal of the plane the hands move in during the downswing.
/// - *Head* metrics compare orientation with address, between takeaway and estimated impact.
/// - *Hip turn* is rotation about the vertical; at impact it is compared with address, positive = open. In a pocket the phone follows the thigh, so it is estimated.
/// - *Hip sway* is peak low-passed horizontal acceleration. It is not a distance.
public struct SwingAnalyzer: SwingAnalyzing {
    public struct Configuration: Sendable {
        /// Assumed distance from the lead shoulder to the wrist sensor, metres.
        public var armRadius = 0.62
        /// Clock uncertainty assumed for watch and arm sensors when no offset was measured.
        public var unknownClockUncertainty: TimeInterval = 0.02
        /// Streams with less data than this over the swing produce no metrics.
        public var minimumCompleteness = 0.4
        public var maximumGap: TimeInterval = 0.25
        /// Backswings smaller than this, in radians, give no through-to-back ratio.
        public var minimumBalanceRotation = 0.05
        /// Watch gyroscopes clip near 2000°/s.
        public var gyroLimit = 34.0
        public init() {}
    }

    public var configuration = Configuration()

    public init() {}

    public func makeDetector(source: SensorSource, club: Club, settings: UserSettings) -> any SwingDetecting {
        var c = DetectorConfiguration(source: source, stroke: club.stroke, sensitivity: settings.detectionSensitivity)
        if let tuning = settings.detectorTuning[club.stroke.rawValue] { c.apply(tuning) }
        c.expectedVerticalTurn = settings.handedness.mirror
        return SwingDetector(source: source, configuration: c)
    }

    public func analyze(_ swing: DetectedSwing, capture: MotionCapture, context: AnalysisContext) -> SwingAnalysis {
        let t = swing.timeline
        let window = t.takeaway...max(t.finish, t.takeaway + 0.1)
        var quality: [StreamQuality] = []
        var streams: [SensorSource: Stream] = [:]
        for source in SensorSource.allCases {
            let samples = Signal.cleaned(capture[source])
            guard let q = Signal.quality(source: source, samples: samples, window: window,
                                         clockUncertainty: clockUncertainty(source, context)) else { continue }
            quality.append(q)
            guard q.completeness >= configuration.minimumCompleteness,
                  let stream = Stream(samples, quality: q, timeline: t, calibration: context.calibrations[source],
                                      detector: swing.source) else { continue }
            streams[source] = stream
        }

        var metrics = tempo(swing, stream: streams[swing.source])
        var path: PathSketch?, hipTurn: HipTurnCurve?
        let lead: SensorSource? = context.settings.watchIsOnLeadWrist ? .watch : nil
        let wrist = [lead, .externalLeadArm, .watch, .externalTrailArm].compactMap { $0 }.first { streams[$0] != nil }
        var wristPeak: TimeInterval?, hipPeak: TimeInterval?
        if let wrist, let stream = streams[wrist] {
            metrics += wristMetrics(stream, source: wrist, timeline: t, context: context, peak: &wristPeak)
            path = handPath(stream, swing: t)?.sketch(t)
        }
        if let head = streams[.headphones] { metrics += headMetrics(head, timeline: t) }
        if let phone = streams[.phone] {
            metrics += hipMetrics(phone, timeline: t, context: context, peak: &hipPeak, curve: &hipTurn)
        }
        if let wrist, let wristPeak, let hipPeak, let a = streams[wrist], let b = streams[.phone] {
            // The two clocks err independently.
            let uncertainty = hypot(a.quality.clockUncertainty, b.quality.clockUncertainty)
            let placement = context.settings.phonePlacement == .waistband ? 0.8 : 0.65
            let confidence = placement * a.dataFactor * b.dataFactor / (1 + pow(uncertainty / 0.03, 2))
            if confidence >= 0.05 {
                metrics.append(Metric(kind: .hipToWristLag, value: (wristPeak - hipPeak) * 1000,
                                      provenance: .estimated, confidence: confidence, sources: [wrist, .phone]))
            }
        }
        metrics.removeAll { !$0.value.isFinite }
        let data = streams[swing.source]?.dataFactor ?? 0.4
        return SwingAnalysis(metrics: metrics, quality: quality, confidence: min(1, swing.confidence * data), path: path, hipTurn: hipTurn)
    }

    // MARK: Groups

    private func tempo(_ swing: DetectedSwing, stream: Stream?) -> [Metric] {
        let t = swing.timeline, sources = [swing.source]
        let confidence = swing.confidence * (stream?.dataFactor ?? 0.4)
        // Impact and top come from a model of the swing, so everything that uses them inherits that.
        let hip = swing.source == .phone
        var output = [
            Metric(kind: .backswingDuration, value: t.backswingDuration, provenance: hip ? .estimated : .calculated,
                   confidence: confidence, sources: sources),
            Metric(kind: .downswingDuration, value: t.downswingDuration, provenance: .estimated,
                   confidence: confidence * (hip ? 0.7 : 0.9), sources: sources),
            Metric(kind: .swingDuration, value: t.swingDuration, provenance: .estimated,
                   confidence: confidence * (hip ? 0.8 : 0.95), sources: sources),
        ]
        if let ratio = t.tempoRatio {
            output.append(Metric(kind: .tempoRatio, value: ratio, provenance: .estimated,
                                 confidence: confidence * (hip ? 0.6 : 0.9), sources: sources))
        }
        return output
    }

    private func wristMetrics(_ stream: Stream, source: SensorSource, timeline t: SwingTimeline,
                              context: AnalysisContext, peak: inout TimeInterval?) -> [Metric] {
        var output: [Metric] = []
        var confidence = 0.95 * stream.dataFactor * stream.timingFactor * stream.calibrationFactor
        let onLeadArm = source == .externalLeadArm || (source == .watch && context.settings.watchIsOnLeadWrist)
        if !onLeadArm { confidence *= 0.7 }
        func add(_ kind: MetricKind, _ value: Double, _ provenance: MetricProvenance, _ factor: Double = 1) {
            output.append(Metric(kind: kind, value: value, provenance: provenance,
                                 confidence: confidence * factor, sources: [source]))
        }
        let down = stream.indices(t.top, t.impact), back = stream.indices(t.takeaway, t.top)
        let hitting = stream.indices(t.top, max(t.followThrough, t.impact + 0.06))
        guard down.count >= 3, back.count >= 3, let peakIndex = hitting.max(by: {
            simd_length_squared(stream.rate[$0]) < simd_length_squared(stream.rate[$1])
        }) else { return [] }

        let peakRate = simd_length(stream.rate[peakIndex])
        let clipped = peakRate >= configuration.gyroLimit
        add(.peakWristAngularVelocity, peakRate.degrees, .measured, clipped ? 0.5 : 1)
        if let raw = stream.samples.filter({ $0.timestamp >= t.takeaway && $0.timestamp <= t.finish })
            .map(\.accelerationMagnitude).max() {
            add(.peakWristAcceleration, raw, .measured)
        }

        peak = stream.peakTime(in: hitting, simd_length)
        let backRotation = stream.rotation(back), downRotation = stream.rotation(down)
        let difference = simd_normalizeSafe(downRotation) - simd_normalizeSafe(backRotation)
        guard simd_length(difference) > 0.5 else { return output }
        let axis = simd_normalize(difference)
        let velocity = handVelocity(stream, timeline: t)

        // Hand plane: the plane containing the hands' velocity through the downswing. Without usable
        // velocity, the plane swept by the forearm.
        let motion: [Vector3]
        if let velocity {
            motion = down.map { velocity[$0] }
        } else {
            let directions = down.map { stream.attitude[$0].act(Vector3(1, 0, 0)) }
            let center = directions.reduce(.zero, +) / Double(directions.count)
            motion = directions.map { $0 - center }
        }
        let normal = planeNormal(motion)
        if let normal {
            // Slow, short strokes barely define a plane.
            let speed = velocity?.map(simd_length).max() ?? 0
            let factor = velocity != nil ? 0.2 + 0.6 * Signal.ramp(speed, 0.8, 3) : (source == .watch ? 0.45 : 0.3)
            add(.swingPlaneAngle, acos(min(1, abs(normal.z))).degrees, .estimated, factor)
            let off = motion.reduce(0) { $0 + pow(simd_dot($1, normal), 2) }
            let all = motion.reduce(0) { $0 + simd_length_squared($1) }
            if all > 0 { add(.planeDeviation, asin(min(1, (off / all).squareRoot())).degrees, .estimated, 0.9 * factor) }
        }

        // The mounting of external sensors cannot be verified.
        let rollFactor = (source == .watch ? 0.85 : 0.6) * (normal == nil ? 0.6 : 1)
        add(.wristRotationBackswing, abs(stream.roll(back, planeNormal: normal)).degrees, .calculated, rollFactor)
        add(.wristRotationDownswing, abs(stream.roll(down, planeNormal: normal)).degrees, .calculated, rollFactor * (clipped ? 0.6 : 1))
        if let roll = stream.rollFromAddress(at: t.impact) {
            // The forearm turns fast here, so an impact estimate a few milliseconds off costs several degrees.
            add(.wristRotationAtImpact, -context.settings.handedness.mirror * roll.degrees, .estimated,
                0.7 * rollFactor * (clipped ? 0.6 : 1))
            let near = stream.indices(t.impact - 0.01, t.impact + 0.01)
            let speeds = near.map { abs(simd_dot(stream.rate[$0], stream.attitude[$0].act(Vector3(1, 0, 0)))) }
            if !speeds.isEmpty {
                add(.forearmSpeedAtImpact, (speeds.reduce(0, +) / Double(speeds.count)).degrees, .estimated, 0.7 * rollFactor * (clipped ? 0.6 : 1))
            }
        }
        let through = stream.indices(t.impact, t.finish)
        if through.count >= 3, stream.covers(t.finish) {
            let rotation = abs(simd_dot(stream.rotation(through), axis)), before = abs(simd_dot(backRotation, axis))
            add(.followThroughRotation, rotation.degrees, .calculated, 0.85)
            if before > configuration.minimumBalanceRotation { add(.strokeBalance, rotation / before, .estimated, 0.8) }
        }

        // Arm radius × rotation rate is the fallback, and the only available check on the integral.
        let arm = configuration.armRadius * abs(simd_dot(stream.rate[peakIndex], axis))
        if let best = velocity?.map(simd_length).max(), best > 0, arm > 0 {
            add(.peakWristSpeed, best, .estimated, 0.35 + 0.3 * Signal.ramp(min(arm / best, best / arm), 0.3, 0.8))
        } else if arm > 0 {
            add(.peakWristSpeed, arm, .estimated, 0.35)
        }
        return output
    }

    /// Hand velocity in m/s on the stream's grid, from just before takeaway to the follow-through.
    ///
    /// Integrates gravity-free acceleration, assuming the hands are at rest at takeaway. Any constant
    /// acceleration left in the address window is removed. Integration lasts about a second, which limits
    /// drift. nil without a quiet address or with gaps.
    private func handVelocity(_ stream: Stream, timeline t: SwingTimeline) -> [Vector3]? {
        let range = stream.indices(t.takeaway - 0.05, max(t.followThrough, t.impact + 0.06))
        guard stream.hasQuietAddress, stream.quality.largestGap < 0.05, range.count > 10 else { return nil }
        var velocity = [Vector3](repeating: .zero, count: range.upperBound)
        for i in range.dropFirst() {
            velocity[i] = velocity[i - 1] + (stream.acceleration[i] + stream.acceleration[i - 1] - 2 * stream.accelerationBias)
                * (9.80665 * Stream.interval / 2)
        }
        return velocity
    }

    private func headMetrics(_ stream: Stream, timeline t: SwingTimeline) -> [Metric] {
        let range = stream.indices(t.takeaway, t.impact)
        guard range.count >= 3, stream.covers(t.impact) else { return [] }
        let confidence = 0.9 * stream.dataFactor * stream.timingFactor * stream.calibrationFactor
        var output: [Metric] = []
        func add(_ kind: MetricKind, _ value: Double, _ provenance: MetricProvenance, _ factor: Double = 1) {
            output.append(Metric(kind: kind, value: value, provenance: provenance,
                                 confidence: confidence * factor, sources: [.headphones]))
        }
        let peakRange = stream.indices(t.takeaway, t.impact + 0.05)
        add(.headPeakAngularVelocity, (peakRange.map { simd_length(stream.rate[$0]) }.max() ?? 0).degrees, .measured)
        guard let base = stream.baseline else { return output }

        // Yaw is turn about the vertical. The rest splits into nod about the ear axis and tilt about the nose axis.
        // A golfer looks down at address, so of the two device axes in the ear-nose plane the level one is the
        // ear axis. This avoids relying on a headphone axis convention.
        let x = base.attitude.act(Vector3(1, 0, 0)), y = base.attitude.act(Vector3(0, 1, 0))
        let level = abs(x.z) <= abs(y.z) ? x : y
        let ear = simd_normalize(Vector3(level.x, level.y, 0))
        let nose = simd_cross(Vector3(0, 0, 1), ear)
        var yaw: [Double] = [], pitch: [Double] = [], roll: [Double] = [], total: [Double] = []
        for i in range {
            let relative = stream.attitude[i] * base.attitude.inverse
            let turn = relative.twist(about: Vector3(0, 0, 1))
            let tilt = (Quaternion(angle: -turn, axis: Vector3(0, 0, 1)) * relative).rotationVector
            yaw.append(turn); pitch.append(simd_dot(tilt, ear)); roll.append(simd_dot(tilt, nose))
            total.append(stream.attitude[i].angle(to: base.attitude))
        }
        func spread(_ x: [Double]) -> Double { ((x.max() ?? 0) - (x.min() ?? 0)).degrees }
        let factor = base.isStored ? 0.5 : 1.0
        add(.headPitchRange, spread(pitch), .calculated, factor)
        add(.headRollRange, spread(roll), .calculated, factor)
        // A stored baseline has an unrelated heading, so anything involving yaw needs a live address.
        guard !base.isStored else { return output }
        add(.headYawRange, spread(yaw.unwrapped()), .calculated)
        let atImpact = stream.indices(t.impact - 0.03, t.impact + 0.03)
        if let angle = atImpact.map({ stream.attitude[$0].angle(to: base.attitude) }).max() {
            add(.headPeakRotationAtImpact, angle.degrees, .calculated, 0.9)
        }
        // 100 = no rotation from address; falls to 37 at 20° RMS.
        let rms = (total.reduce(0) { $0 + $1 * $1 } / Double(total.count)).squareRoot().degrees
        add(.headStability, 100 * exp(-rms / 20), .calculated, 0.95)
        return output
    }

    private func hipMetrics(_ stream: Stream, timeline t: SwingTimeline, context: AnalysisContext,
                            peak: inout TimeInterval?, curve: inout HipTurnCurve?) -> [Metric] {
        let range = stream.indices(t.takeaway, t.impact)
        guard range.count >= 3, stream.covers(t.impact) else { return [] }
        let waist = context.settings.phonePlacement == .waistband
        let confidence = (waist ? 0.8 : 0.6) * stream.dataFactor * stream.timingFactor * stream.calibrationFactor
        var output: [Metric] = []
        func add(_ kind: MetricKind, _ value: Double, _ provenance: MetricProvenance, _ factor: Double = 1) {
            output.append(Metric(kind: kind, value: value, provenance: provenance,
                                 confidence: confidence * factor, sources: [.phone]))
        }
        let mirror = context.settings.handedness.mirror
        // Hips start down before the arms and may peak just before the arms reach the top.
        let turning = stream.indices(t.top - 0.15, t.impact + 0.05)
        if let best = turning.max(by: { mirror * stream.rate[$0].z < mirror * stream.rate[$1].z }) {
            let rate = mirror * stream.rate[best].z
            if rate > 0 {
                add(.hipPeakAngularVelocity, rate.degrees, waist ? .calculated : .estimated)
                if rate > 0.5 { peak = stream.peakTime(in: turning) { mirror * $0.z } }
            }
        }
        // The largest sustained push, after removing foot and impact shocks.
        let horizontal = stream.slowAcceleration
        if let sway = range.map({ i -> Double in
            let a = horizontal[i] - stream.accelerationBias
            return hypot(a.x, a.y)
        }).max() { add(.hipSwayIndicator, sway, .estimated, 0.5) }

        guard let base = stream.baseline else { return output }
        let up = base.attitude.inverse.act(Vector3(0, 0, 1))
        let tilt = range.map { acos(min(1, max(-1, stream.attitude[$0].act(up).z))) }.max() ?? 0
        add(.hipTiltRange, tilt.degrees, waist ? .calculated : .estimated, base.isStored ? 0.5 : 0.8)
        guard !base.isStored else { return output }
        // Positive = toward the target for either hand.
        let turn = range.map { mirror * (stream.attitude[$0] * base.attitude.inverse).twist(about: Vector3(0, 0, 1)) }
            .unwrapped()
        guard let deepest = turn.indices.min(by: { turn[$0] < turn[$1] }), let last = turn.last else { return output }
        let start = turn[0]
        add(.hipTurnBackswing, max(0, start - turn[deepest]).degrees, waist ? .calculated : .estimated)
        add(.hipTurnDownswing, max(0, last - turn[deepest]).degrees, .estimated, 0.9)
        // The first value is measured from the address attitude, so the last one is too.
        add(.hipTurnAtImpact, last.degrees, .estimated, 0.85)
        curve = HipTurnCurve(degrees: (0..<HipTurnCurve.pointCount).map { point in
            let time = t.takeaway + (t.impact - t.takeaway) * Double(point) / Double(HipTurnCurve.pointCount - 1)
            let place = min(Double(turn.count - 1), max(0, (time - stream.start) / Stream.interval - Double(range.lowerBound)))
            let i = min(Int(place), turn.count - 2)
            return Float((turn[i] + (turn[i + 1] - turn[i]) * (place - Double(i))).degrees)
        })
        return output
    }

    private func clockUncertainty(_ source: SensorSource, _ context: AnalysisContext) -> TimeInterval {
        if let offset = context.clockOffsets[source] { return max(0, offset.uncertainty) }
        switch source {
        case .phone, .headphones: return 0
        case .watch, .externalLeadArm, .externalTrailArm: return configuration.unknownClockUncertainty
        }
    }
}

// MARK: - Stream

/// One sensor resampled to a uniform grid in the reference frame, bias-corrected, with its address baseline.
struct Stream {
    static let interval: TimeInterval = 0.005

    struct Baseline {
        var attitude: Quaternion
        /// From calibration: tilt is usable, heading is not.
        var isStored: Bool
    }

    let samples: [MotionSample]
    let quality: StreamQuality
    let start: TimeInterval
    let attitude: [Quaternion]
    /// rad/s, reference frame, zero-lag filtered.
    let rate: [Vector3]
    /// g, reference frame.
    let acceleration: [Vector3]
    let slowAcceleration: [Vector3]
    let accelerationBias: Vector3
    let hasQuietAddress: Bool
    let baseline: Baseline?
    let dataFactor: Double
    let timingFactor: Double
    let calibrationFactor: Double

    init?(_ cleaned: [MotionSample], quality: StreamQuality, timeline t: SwingTimeline,
          calibration: SensorCalibration?, detector: SensorSource) {
        guard let first = cleaned.first, cleaned.count >= 8 else { return nil }
        samples = cleaned
        self.quality = quality
        // Long gaps are bridged here and paid for in `dataFactor`.
        let grid = Signal.resample(cleaned, interval: Self.interval, maxGap: .infinity)
        guard grid.count >= 8 else { return nil }
        start = first.timestamp
        attitude = grid.map(\.attitude)

        // Address window: the last quiet moment before takeaway.
        let window = cleaned.filter { $0.timestamp >= max(t.address, t.takeaway - 0.6) && $0.timestamp <= t.takeaway - 0.02 }
        let mean = window.reduce(Vector3.zero) { $0 + $1.rotationRate } / Double(max(1, window.count))
        let spread = (window.reduce(0) { $0 + simd_length_squared($1.rotationRate - mean) }
            / Double(max(1, window.count))).squareRoot()
        let span = (window.last?.timestamp ?? 0) - (window.first?.timestamp ?? 0)
        let quiet = window.count >= 5 && span >= 0.15 && spread < 0.15 && simd_length(mean) < 0.1
        hasQuietAddress = quiet
        // Bias from under half a second also contains real slow motion, so prefer calibration when it exists.
        let bias = calibration?.gyroBias ?? (quiet && span >= 0.4 && spread < 0.05 ? mean : .zero)
        rate = Signal.zeroLagLowPass(grid.map { $0.attitude.act($0.rotationRate - bias) }, cutoff: 25, interval: Self.interval)
        acceleration = grid.map { $0.attitude.act($0.userAcceleration) }
        slowAcceleration = Signal.zeroLagLowPass(acceleration, cutoff: 4, interval: Self.interval)
        accelerationBias = quiet
            ? window.reduce(.zero) { $0 + $1.attitude.act($1.userAcceleration) } / Double(window.count) : .zero

        let near = cleaned.filter { abs($0.timestamp - t.takeaway) <= 0.06 }
        if quiet, let q = Signal.meanAttitude(window.suffix(max(3, window.count / 2)).map(\.attitude)) {
            baseline = Baseline(attitude: q, isStored: false)
        } else if let q = Signal.meanAttitude(near.map(\.attitude)) {
            baseline = Baseline(attitude: q, isStored: false)
        } else if let q = calibration?.addressAttitude {
            baseline = Baseline(attitude: q.normalized, isStored: true)
        } else {
            baseline = nil
        }

        let expected = 1 / max(1, quality.sampleRate)
        dataFactor = (0.3 + 0.7 * Signal.ramp(quality.completeness, 0.4, 0.98))
            * (1 - 0.6 * Signal.ramp(quality.largestGap, max(0.03, expected * 2.5), 0.25))
            * (quality.sampleRate < 40 ? 0.8 : 1)
        // Phase times come from another device's clock unless this sensor detected the swing.
        timingFactor = quality.source == detector ? 1 : 1 / (1 + pow(quality.clockUncertainty / 0.08, 2))
        let addressFactor = quiet ? 1.0 : 0.8
        calibrationFactor = addressFactor * (calibration.map { 0.7 + 0.3 * min(1, max(0, $0.quality)) } ?? 0.92)
    }

    func indices(_ from: TimeInterval, _ to: TimeInterval) -> Range<Int> {
        let low = max(0, Int(((from - start) / Self.interval).rounded(.up)))
        let high = min(rate.count, Int(((to - start) / Self.interval).rounded(.down)) + 1)
        return low < high ? low..<high : 0..<0
    }

    func covers(_ time: TimeInterval) -> Bool {
        start + Double(rate.count) * Self.interval >= time - 0.03
    }

    func rotation(_ range: Range<Int>) -> Vector3 {
        guard let last = range.last else { return .zero }
        let sum = rate[range].reduce(.zero, +) - (rate[range.lowerBound] + rate[last]) / 2
        return sum * Self.interval
    }

    /// Net rotation about the sensor's own X axis. With a plane normal n, solves rate = a·n + b·x for b, so
    /// arm swing about a forearm that is not square to n is not counted as roll.
    func roll(_ range: Range<Int>, planeNormal n: Vector3?) -> Double {
        range.reduce(0) { total, i in
            let x = attitude[i].act(Vector3(1, 0, 0)), along = simd_dot(rate[i], x)
            guard let n else { return total + along }
            let shared = simd_dot(n, x)
            guard abs(shared) < 0.7 else { return total + along }
            return total + (along - shared * simd_dot(rate[i], n)) / (1 - shared * shared)
        } * Self.interval
    }

    /// Twist about the forearm since address, looking from elbow to hand, positive clockwise. nil without a live
    /// address or when the forearm was close to level there: a watch may be worn with X toward the hand or the
    /// elbow, and only the slope of the hanging forearm tells which.
    func rollFromAddress(at time: TimeInterval) -> Double? {
        guard let base = baseline, !base.isStored, covers(time) else { return nil }
        let slope = base.attitude.act(Vector3(1, 0, 0)).z
        guard abs(slope) > 0.25 else { return nil }
        let position = min(Double(attitude.count - 1), max(0, (time - start) / Self.interval))
        let i = Int(position), next = min(i + 1, attitude.count - 1)
        let now = attitude[i].slerp(to: attitude[next], fraction: position - Double(i))
        return (slope < 0 ? 1 : -1) * (base.attitude.inverse * now).twist(about: Vector3(1, 0, 0))
    }

    func peakTime(in range: Range<Int>, _ value: (Vector3) -> Double) -> TimeInterval? {
        guard let i = range.max(by: { value(rate[$0]) < value(rate[$1]) }) else { return nil }
        guard i > 0, i + 1 < rate.count else { return start + Double(i) * Self.interval }
        let offset = Signal.parabolicOffset(value(rate[i - 1]), value(rate[i]), value(rate[i + 1]))
        return start + (Double(i) + offset) * Self.interval
    }
}

func simd_normalizeSafe(_ v: Vector3) -> Vector3 {
    let length = simd_length(v)
    return length > 1e-9 ? v / length : .zero
}

extension Double {
    var degrees: Double { self * 180 / .pi }
}

extension Quaternion {
    /// Axis × angle of the shorter rotation.
    var rotationVector: Vector3 {
        let v = Vector3(x, y, z) * (w < 0 ? -1 : 1)
        let length = simd_length(v)
        return length > 1e-12 ? v / length * (2 * atan2(length, abs(w))) : .zero
    }
}

extension [Double] {
    /// Removes 2π jumps from an angle sequence.
    func unwrapped() -> [Double] {
        var output = self
        for i in indices.dropFirst() {
            output[i] = output[i - 1] + (self[i] - self[i - 1]).remainder(dividingBy: 2 * .pi)
        }
        return output
    }
}
