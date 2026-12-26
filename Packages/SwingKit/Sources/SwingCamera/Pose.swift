import Foundation

public enum PoseJoint: String, Codable, Sendable, CaseIterable, Hashable {
    case nose, neck
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle

    /// Segments of the drawn skeleton.
    public static let bones: [(PoseJoint, PoseJoint)] = [
        (.nose, .neck), (.leftShoulder, .rightShoulder), (.leftHip, .rightHip),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist), (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.leftShoulder, .leftHip), (.rightShoulder, .rightHip),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle), (.rightHip, .rightKnee), (.rightKnee, .rightAnkle),
    ]
}

/// Position in the upright image, 0...1 on both axes, origin at the bottom left (Vision's convention).
public struct PosePoint: Codable, Sendable, Hashable {
    public var x, y: Double
    /// 0...1
    public var confidence: Double
    public init(x: Double, y: Double, confidence: Double) { self.x = x; self.y = y; self.confidence = confidence }
}

/// One golfer in one video frame. Joints the detector did not find are absent.
public struct PoseFrame: Codable, Sendable, Hashable {
    /// Capture time in seconds on the device's monotonic clock.
    public var timestamp: TimeInterval
    /// Image width divided by height.
    public var aspectRatio: Double
    public var joints: [PoseJoint: PosePoint]

    public init(timestamp: TimeInterval, aspectRatio: Double, joints: [PoseJoint: PosePoint]) {
        self.timestamp = timestamp; self.aspectRatio = aspectRatio; self.joints = joints
    }

    /// Location in units of image height, so distances and angles are undistorted. nil below the threshold.
    public func position(_ joint: PoseJoint, minimumConfidence: Double) -> SIMD2<Double>? {
        guard let p = joints[joint], p.confidence >= minimumConfidence, p.x.isFinite, p.y.isFinite else { return nil }
        return SIMD2(p.x * aspectRatio, p.y)
    }

    /// Where a joint lies in a view that shows the image aspect-fitted and centred. View coordinates point down.
    public func viewPoint(_ joint: PoseJoint, in size: (width: Double, height: Double), minimumConfidence: Double) -> (x: Double, y: Double)? {
        guard let p = joints[joint], p.confidence >= minimumConfidence, aspectRatio > 0 else { return nil }
        let height = min(size.height, size.width / aspectRatio), width = height * aspectRatio
        return ((size.width - width) / 2 + p.x * width, (size.height - height) / 2 + (1 - p.y) * height)
    }

    /// The same pose in an image turned clockwise by `degrees`, a multiple of 90.
    public func rotated(clockwise degrees: Double) -> PoseFrame {
        let turns = ((Int((degrees / 90).rounded()) % 4) + 4) % 4
        guard turns != 0 else { return self }
        var result = self
        result.joints = joints.mapValues { p in
            switch turns {
            case 1: PosePoint(x: p.y, y: 1 - p.x, confidence: p.confidence)
            case 2: PosePoint(x: 1 - p.x, y: 1 - p.y, confidence: p.confidence)
            default: PosePoint(x: 1 - p.y, y: p.x, confidence: p.confidence)
            }
        }
        if turns != 2, aspectRatio > 0 { result.aspectRatio = 1 / aspectRatio }
        return result
    }

    /// Only for drawing over a mirrored preview; joints keep their names.
    public func mirrored() -> PoseFrame {
        var result = self
        result.joints = joints.mapValues { PosePoint(x: 1 - $0.x, y: $0.y, confidence: $0.confidence) }
        return result
    }
}
