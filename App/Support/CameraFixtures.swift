#if DEBUG
import Foundation
import SwingCamera

/// A made-up filmed swing for screenshots and tests, because the simulator has no camera.
enum CameraFixtures {
    static let sways: [CameraSway] = [
        sway(top: -1.4, impact: 2.9, backswing: 0.84, downswing: 0.27),
        sway(top: -2.3, impact: 3.6, backswing: 0.79, downswing: 0.26),
        sway(top: -0.9, impact: 2.2, backswing: 0.88, downswing: 0.28),
    ]

    private static func sway(top: Double, impact: Double, backswing: Double, downswing: Double) -> CameraSway {
        let share = backswing / (backswing + downswing)
        let curve = (0..<CameraSway.pointCount).map { point -> Double in
            let time = Double(point) / Double(CameraSway.pointCount - 1)
            return time < share ? top * ease(time / share) : top + (impact - top) * ease((time - share) / (1 - share))
        }
        return CameraSway(top: top, impact: impact, backswing: backswing, downswing: downswing, curve: curve)
    }

    /// A right-handed golfer facing the camera: takeaway at 1 s, top at 1.85 s, impact at 2.12 s.
    static let take: PoseTake = {
        let aspect = 9.0 / 16
        let frames = (0..<105).map { index -> PoseFrame in
            let time = Double(index) / 30
            // Degrees the arms have swung from hanging down, positive toward the target.
            let swing: Double = switch time {
            case ..<1: 0
            case ..<1.85: -140 * ease((time - 1) / 0.85)
            case ..<2.12: -140 + 140 * ease((time - 1.85) / 0.27)
            default: 140 * ease((time - 2.12) / 0.4)
            }
            let slide: Double = switch time {
            case ..<1: 0
            case ..<1.85: -0.012 * ease((time - 1) / 0.85)
            default: -0.012 + 0.04 * ease((time - 1.85) / 0.3)
            }
            let turn = min(1, abs(swing) / 140), angle = swing * .pi / 180
            let hands = (x: 0.28 * sin(angle), y: 0.68 - 0.28 * cos(angle))
            let half = 0.085 * (1 - 0.35 * turn)
            var joints: [PoseJoint: PosePoint] = [:]
            // Distances from the middle in image heights.
            func put(_ joint: PoseJoint, _ x: Double, _ y: Double) {
                joints[joint] = PosePoint(x: 0.5 + x / aspect, y: y, confidence: 0.9)
            }
            put(.nose, 0, 0.79); put(.neck, 0, 0.71)
            // The golfer's left side is on the right of the picture.
            let sides: [(side: Double, joints: [PoseJoint])] = [
                (1, [.leftShoulder, .leftElbow, .leftWrist, .leftHip, .leftKnee, .leftAnkle]),
                (-1, [.rightShoulder, .rightElbow, .rightWrist, .rightHip, .rightKnee, .rightAnkle]),
            ]
            for (side, body) in sides {
                put(body[0], side * half, 0.69)
                put(body[1], (side * half + hands.x) / 2 + side * 0.02, (0.69 + hands.y) / 2)
                put(body[2], hands.x + side * 0.01, hands.y)
                put(body[3], slide + side * 0.05, 0.47)
                put(body[4], slide * 0.5 + side * 0.07, 0.29)
                put(body[5], side * 0.09, 0.1)
            }
            return PoseFrame(timestamp: time, aspectRatio: aspect, joints: joints)
        }
        return PoseTake(frames: frames)
    }()

    private static func ease(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * (3 - 2 * x) }
}
#endif
