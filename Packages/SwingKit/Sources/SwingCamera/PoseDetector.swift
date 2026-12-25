import CoreVideo
import Foundation
import Vision

/// On-device body pose detection. Uses the `VN` request because the newer Swift API needs iOS 18.
public struct PoseDetector: Sendable {
    private static let names: [VNHumanBodyPoseObservation.JointName: PoseJoint] = [
        .nose: .nose, .neck: .neck, .leftShoulder: .leftShoulder, .rightShoulder: .rightShoulder,
        .leftElbow: .leftElbow, .rightElbow: .rightElbow, .leftWrist: .leftWrist, .rightWrist: .rightWrist,
        .leftHip: .leftHip, .rightHip: .rightHip, .leftKnee: .leftKnee, .rightKnee: .rightKnee,
        .leftAnkle: .leftAnkle, .rightAnkle: .rightAnkle,
    ]

    public init() {}

    /// The most prominent person in an upright image, or nil when nobody is visible.
    public func detect(in image: CVPixelBuffer, timestamp: TimeInterval) throws -> PoseFrame? {
        let request = VNDetectHumanBodyPoseRequest()
        try VNImageRequestHandler(cvPixelBuffer: image).perform([request])
        let height = CVPixelBufferGetHeight(image)
        guard height > 0 else { return nil }
        let aspect = Double(CVPixelBufferGetWidth(image)) / Double(height)
        let people = try (request.results ?? []).map { observation in
            var joints: [PoseJoint: PosePoint] = [:]
            for (name, point) in try observation.recognizedPoints(.all) where point.confidence > 0 {
                guard let joint = Self.names[name] else { continue }
                joints[joint] = PosePoint(x: point.location.x, y: point.location.y, confidence: Double(point.confidence))
            }
            return PoseFrame(timestamp: timestamp, aspectRatio: aspect, joints: joints)
        }
        // The golfer is the largest person; bystanders on a range stand further away.
        return people.max { Self.extent($0) < Self.extent($1) }.flatMap { $0.joints.isEmpty ? nil : $0 }
    }

    static func extent(_ frame: PoseFrame) -> Double {
        let ys = frame.joints.values.filter { $0.confidence >= 0.1 }.map(\.y)
        return (ys.max() ?? 0) - (ys.min() ?? 0)
    }
}
