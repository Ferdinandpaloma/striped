import Foundation
import simd
import SwingCore

/// Raw reading from an external inertial sensor.
public struct IMUReading: Sendable, Hashable {
    /// Seconds on the sensor's own clock.
    public var timestamp: TimeInterval
    /// rad/s, sensor frame, right-handed.
    public var rotationRate: Vector3
    /// Specific force in g, sensor frame: +1 on the upward axis at rest.
    public var specificForce: Vector3
    /// Sensor → reference (Z up) when the sensor fuses orientation itself.
    public var attitude: Quaternion?

    public init(timestamp: TimeInterval, rotationRate: Vector3, specificForce: Vector3, attitude: Quaternion? = nil) {
        self.timestamp = timestamp; self.rotationRate = rotationRate
        self.specificForce = specificForce; self.attitude = attitude
    }
}

/// Complementary filter for sensors without fused orientation: integrates the gyro and leans toward the
/// accelerometer's vertical only when total acceleration is near 1 g. Heading is relative and drifts slowly.
public struct OrientationFilter: Sendable {
    public struct Configuration: Sendable {
        /// Time constant of the tilt correction, seconds.
        public var correctionTime = 1.0
        /// Accelerometer is ignored when its magnitude is further than this from 1 g.
        public var accelerationGate = 0.15
        /// Longer gaps restart the filter from the accelerometer.
        public var maximumGap: TimeInterval = 0.25
        public init() {}
    }

    private let configuration: Configuration
    private var attitude: Quaternion?
    private var lastTimestamp: TimeInterval?

    public init(configuration: Configuration = .init()) { self.configuration = configuration }

    public mutating func reset() { attitude = nil; lastTimestamp = nil }

    public mutating func process(_ reading: IMUReading) -> MotionSample {
        let dt = lastTimestamp.map { reading.timestamp - $0 } ?? 0
        lastTimestamp = reading.timestamp
        let q: Quaternion
        if let fused = reading.attitude {
            q = fused.normalized
        } else if let previous = attitude, dt > 0, dt <= configuration.maximumGap {
            q = correct(integrate(previous, reading.rotationRate, dt), force: reading.specificForce, dt: dt)
        } else {
            q = Self.level(force: reading.specificForce)
        }
        attitude = q
        let gravity = q.inverse.act(Vector3(0, 0, -1))
        // Core Motion's sign: gravity + userAcceleration equals the negated specific force.
        return MotionSample(timestamp: reading.timestamp, attitude: q, rotationRate: reading.rotationRate,
                            userAcceleration: -reading.specificForce - gravity, gravity: gravity)
    }

    private func integrate(_ q: Quaternion, _ rate: Vector3, _ dt: Double) -> Quaternion {
        (q * Quaternion(angle: simd_length(rate) * dt, axis: rate)).normalized
    }

    private func correct(_ q: Quaternion, force: Vector3, dt: Double) -> Quaternion {
        let magnitude = simd_length(force)
        guard abs(magnitude - 1) < configuration.accelerationGate else { return q }
        let up = q.act(force / magnitude)
        let angle = acos(min(1, max(-1, up.z)))
        let correction = Quaternion(angle: angle * min(1, dt / configuration.correctionTime), axis: simd_cross(up, Vector3(0, 0, 1)))
        return (correction * q).normalized
    }

    /// Shortest rotation that puts the measured vertical on +Z.
    private static func level(force: Vector3) -> Quaternion {
        let magnitude = simd_length(force)
        guard magnitude > 1e-6 else { return .identity }
        return Quaternion(simd_quatd(from: force / magnitude, to: Vector3(0, 0, 1))).normalized
    }
}
