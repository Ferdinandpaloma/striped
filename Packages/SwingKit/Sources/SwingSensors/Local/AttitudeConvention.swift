import Foundation
import simd
import SwingCore

/// Checks attitudes against the measured gravity vector.
///
/// Core Motion does not state in its headers which way `CMAttitude.quaternion` rotates, and headphones could
/// differ from the iPhone. SwingCore needs device → reference with Z up, for which `attitude.act(gravity)`
/// is (0, 0, −1). Rotation about the vertical is not observable from gravity.
public enum AttitudeConvention: Sendable, Equatable {
    case deviceToReference
    case referenceToDevice

    /// Angle in radians between the rotated gravity vector and straight down.
    public static func error(attitude: Quaternion, gravity: Vector3) -> Double {
        let length = simd_length(gravity)
        guard length > 1e-6 else { return .pi }
        return acos(min(1, max(-1, -attitude.normalized.act(gravity / length).z)))
    }
}

/// Chooses the convention that fits gravity and reports when neither does.
public struct AttitudeResolver: Sendable {
    /// Radians. Fusion lag in a fast swing stays well below this on average.
    static let badFit = 15 * Double.pi / 180
    static let goodFit = 5 * Double.pi / 180
    /// About one second at headphone rates.
    static let minimumSamples = 25
    static let smoothing = 0.05

    private var directError = 0.0
    private var inverseError = 0.0
    private var count = 0
    public private(set) var convention = AttitudeConvention.deviceToReference

    public init() {}

    public var isBadFit: Bool {
        count >= Self.minimumSamples && (convention == .deviceToReference ? directError : inverseError) > Self.badFit
    }

    /// Returns a device → reference quaternion.
    public mutating func resolve(_ raw: Quaternion, gravity: Vector3) -> Quaternion {
        let q = raw.normalized
        let direct = AttitudeConvention.error(attitude: q, gravity: gravity)
        let inverse = AttitudeConvention.error(attitude: q.inverse, gravity: gravity)
        count += 1
        let k = max(Self.smoothing, 1 / Double(count))
        directError += k * (direct - directError)
        inverseError += k * (inverse - inverseError)
        if count >= Self.minimumSamples {
            if directError > Self.badFit, inverseError < Self.goodFit { convention = .referenceToDevice }
            if inverseError > Self.badFit, directError < Self.goodFit { convention = .deviceToReference }
        }
        return convention == .deviceToReference ? q : q.inverse
    }
}
