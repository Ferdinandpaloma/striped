import Foundation
import simd
import SwingCore

/// Removes sudden heading jumps that the gyro did not see.
///
/// Headphones choose their own heading reference, and it can change while they are worn: when motion moves to the
/// other earbud, or when another app starts head-tracked audio. Only the rotation about the vertical is corrected,
/// because gravity keeps the tilt right. After a gap nothing can be compared, so the heading is taken as it comes.
struct HeadingContinuity: Sendable {
    /// Radians between the reported and the gyro-predicted heading. Integration error over one sample stays well below.
    static let jump = 12 * Double.pi / 180
    static let longestGap: TimeInterval = 0.2

    private var correction = Quaternion.identity
    private var last: MotionSample?
    private(set) var jumpCount = 0

    /// Input and output attitudes are device → reference.
    mutating func process(_ sample: MotionSample) -> MotionSample {
        var output = sample
        output.attitude = (correction * sample.attitude).normalized
        if let last, case let dt = sample.timestamp - last.timestamp, dt > 0, dt <= Self.longestGap {
            let rate = (last.rotationRate + sample.rotationRate) / 2
            let predicted = last.attitude * Quaternion(angle: simd_length(rate) * dt, axis: rate)
            let error = (predicted * output.attitude.inverse).twist(about: Vector3(0, 0, 1))
            if abs(error) > Self.jump {
                jumpCount += 1
                correction = (Quaternion(angle: error, axis: Vector3(0, 0, 1)) * correction).normalized
                output.attitude = (correction * sample.attitude).normalized
            }
        }
        last = output
        return output
    }

    mutating func reset() { correction = .identity; last = nil }
}
