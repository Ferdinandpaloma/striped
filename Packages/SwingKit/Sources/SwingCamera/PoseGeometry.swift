import Foundation
import simd

public struct PoseConfiguration: Sendable, Hashable {
    /// Joints below this Vision confidence are treated as not seen.
    public var minimumConfidence = 0.3
    /// A shoulder or hip line shorter than this fraction of the torso points at the camera; its tilt is meaningless.
    public var minimumLineLength = 0.2
    /// Torso shorter than this fraction of the image height is too small to measure.
    public var minimumTorsoLength = 0.05
    /// Seconds at the start of a take used as the address reference for shoulder turn.
    public var referenceDuration = 0.5
    /// A joint missing for longer than this restarts its smoothing.
    public var maximumGap = 0.25
    public init() {}
}

/// 2D estimates from one frame. Every value is nil when its joints were not seen well enough.
public struct PoseMetrics: Codable, Sendable, Hashable {
    public var timestamp: TimeInterval
    /// Interior elbow angle in degrees as projected on the image; 180 is straight.
    public var leftElbowAngle, rightElbowAngle: Double?
    /// Degrees from horizontal in the image; positive when the golfer's left side is higher.
    public var shoulderTilt, hipTilt: Double?
    /// Degrees from vertical in the image; positive towards the right edge.
    public var torsoLean: Double?
    /// Degrees 0...90 of shoulder rotation since address, from how much the shoulder line has narrowed.
    /// Direction is unknown, and it only makes sense when the camera faces the golfer.
    public var shoulderTurn: Double?
    /// Wrist positions relative to the hip centre, in torso lengths; x to the image right, y up.
    public var leftWrist, rightWrist: SIMD2<Double>?
    /// Shoulder line length in torso lengths.
    public var shoulderWidth: Double?

    /// Height of the hands above the hip centre in torso lengths: the middle of both wrists, or the one that is visible.
    public var handHeight: Double? {
        let heights = [leftWrist, rightWrist].compactMap { $0?.y }
        return heights.isEmpty ? nil : heights.reduce(0, +) / Double(heights.count)
    }
}

public enum PoseGeometry {
    /// Angle at `vertex` between the directions to `a` and `b`, degrees 0...180.
    public static func angle(_ a: SIMD2<Double>, vertex: SIMD2<Double>, _ b: SIMD2<Double>) -> Double? {
        let u = a - vertex, v = b - vertex
        guard simd_length(u) > 1e-6, simd_length(v) > 1e-6 else { return nil }
        return abs(atan2(u.x * v.y - u.y * v.x, simd_dot(u, v))) * 180 / .pi
    }

    /// Slope of the line in degrees -90...90, positive when `left` is higher, whichever way the golfer faces.
    public static func tilt(left: SIMD2<Double>, right: SIMD2<Double>) -> Double {
        atan2(left.y - right.y, abs(left.x - right.x)) * 180 / .pi
    }

    /// Rotation that foreshortens a line from `reference` to `width`, degrees 0...90.
    public static func turn(width: Double, reference: Double) -> Double? {
        guard reference > 1e-6, width >= 0 else { return nil }
        return acos(min(1, width / reference)) * 180 / .pi
    }

    public static func metrics(for frame: PoseFrame, referenceShoulderWidth: Double? = nil,
                               configuration c: PoseConfiguration = .init()) -> PoseMetrics {
        func at(_ joint: PoseJoint) -> SIMD2<Double>? { frame.position(joint, minimumConfidence: c.minimumConfidence) }
        var result = PoseMetrics(timestamp: frame.timestamp)
        if let s = at(.leftShoulder), let e = at(.leftElbow), let w = at(.leftWrist) {
            result.leftElbowAngle = angle(s, vertex: e, w)
        }
        if let s = at(.rightShoulder), let e = at(.rightElbow), let w = at(.rightWrist) {
            result.rightElbowAngle = angle(s, vertex: e, w)
        }
        // Everything below is scaled by the torso, which needs all four corners.
        guard let ls = at(.leftShoulder), let rs = at(.rightShoulder), let lh = at(.leftHip), let rh = at(.rightHip) else {
            return result
        }
        let hips = (lh + rh) / 2, spine = (ls + rs) / 2 - hips
        let torso = simd_length(spine)
        guard torso >= c.minimumTorsoLength else { return result }
        result.torsoLean = atan2(spine.x, spine.y) * 180 / .pi
        let shoulderWidth = simd_distance(ls, rs) / torso
        result.shoulderWidth = shoulderWidth
        if shoulderWidth >= c.minimumLineLength { result.shoulderTilt = tilt(left: ls, right: rs) }
        if simd_distance(lh, rh) / torso >= c.minimumLineLength { result.hipTilt = tilt(left: lh, right: rh) }
        if let reference = referenceShoulderWidth { result.shoulderTurn = turn(width: shoulderWidth, reference: reference) }
        result.leftWrist = at(.leftWrist).map { ($0 - hips) / torso }
        result.rightWrist = at(.rightWrist).map { ($0 - hips) / torso }
        return result
    }
}

/// A short recorded sequence of poses. Holds no video.
public struct PoseTake: Codable, Sendable, Hashable {
    public let frames: [PoseFrame]
    public let metrics: [PoseMetrics]
    private let referenceCount: Int

    public init(frames: [PoseFrame], configuration: PoseConfiguration = .init()) {
        self.frames = frames
        let opening = frames.prefix { $0.timestamp - (frames.first?.timestamp ?? 0) <= configuration.referenceDuration }
        referenceCount = opening.count
        // Without square-on shoulders at address there is nothing to measure foreshortening against.
        let width = Self.median(opening.compactMap { PoseGeometry.metrics(for: $0, configuration: configuration).shoulderWidth })
        let reference = width.flatMap { $0 >= configuration.minimumLineLength * 2 ? $0 : nil }
        metrics = frames.map {
            PoseGeometry.metrics(for: $0, referenceShoulderWidth: reference, configuration: configuration)
        }
    }

    public var duration: TimeInterval { (frames.last?.timestamp ?? 0) - (frames.first?.timestamp ?? 0) }

    private static func median(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.sorted()[values.count / 2]
    }

    /// Median over the start of the take, when the golfer stands at address.
    public func startValue(_ value: (PoseMetrics) -> Double?) -> Double? {
        Self.median(metrics.prefix(referenceCount).compactMap(value))
    }

    /// Seconds after the start at which the hands are highest in the image. That can be the top or the finish.
    public var highestHandsTime: TimeInterval? {
        let best = metrics.filter { $0.handHeight != nil }.max { $0.handHeight! < $1.handHeight! }
        return best.map { $0.timestamp - metrics[0].timestamp }
    }

    /// Index of the frame closest to `time` seconds after the start.
    public func index(at time: TimeInterval) -> Int? {
        guard let start = frames.first?.timestamp else { return nil }
        return frames.indices.min { abs(frames[$0].timestamp - start - time) < abs(frames[$1].timestamp - start - time) }
    }
}
