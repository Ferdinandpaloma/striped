import Foundation

/// How a number came to exist. The UI must always surface this.
public enum MetricProvenance: String, Codable, Sendable, CaseIterable {
    /// Read directly from a sensor.
    case measured
    /// Deterministic arithmetic on measured values.
    case calculated
    /// Model- or assumption-based; may be biased.
    case estimated
}

public enum MetricUnit: String, Codable, Sendable {
    case seconds, ratio, degrees, degreesPerSecond, metersPerSecond, g, score, milliseconds
    public var symbol: String {
        switch self {
        case .seconds: "s"
        case .ratio: ": 1"
        case .degrees: "°"
        case .degreesPerSecond: "°/s"
        case .metersPerSecond: "m/s"
        case .g: "g"
        case .score: "%"
        case .milliseconds: "ms"
        }
    }
}

public enum MetricGroup: String, Codable, Sendable, CaseIterable, Identifiable {
    case tempo, wrist, head, hip, sequence
    public var id: String { rawValue }
}

public enum MetricKind: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    // Tempo
    case backswingDuration, downswingDuration, swingDuration, tempoRatio
    // Wrist / instrumented arm
    case peakWristAngularVelocity, wristRotationBackswing, wristRotationDownswing
    case peakWristSpeed, peakWristAcceleration, swingPlaneAngle, planeDeviation, followThroughRotation
    /// Forearm roll at estimated impact compared with address. Positive = rolled closed (toward the target side).
    case wristRotationAtImpact
    /// How fast the forearm turns about its own length at estimated impact, in either direction.
    case forearmSpeedAtImpact
    /// Rotation through over rotation back.
    case strokeBalance
    // Head (orientation relative to address; never position)
    case headYawRange, headPitchRange, headRollRange, headPeakRotationAtImpact, headPeakAngularVelocity, headStability
    // Hip
    case hipTurnBackswing, hipTurnDownswing, hipPeakAngularVelocity, hipTiltRange, hipSwayIndicator
    /// Positive = open toward the target compared with address.
    case hipTurnAtImpact
    // Cross-device: positive means hips peaked before wrist
    case hipToWristLag

    public var id: String { rawValue }

    public var group: MetricGroup {
        switch self {
        case .backswingDuration, .downswingDuration, .swingDuration, .tempoRatio: .tempo
        case .peakWristAngularVelocity, .wristRotationBackswing, .wristRotationDownswing, .peakWristSpeed,
             .peakWristAcceleration, .swingPlaneAngle, .planeDeviation, .followThroughRotation,
             .wristRotationAtImpact, .forearmSpeedAtImpact, .strokeBalance: .wrist
        case .headYawRange, .headPitchRange, .headRollRange, .headPeakRotationAtImpact,
             .headPeakAngularVelocity, .headStability: .head
        case .hipTurnBackswing, .hipTurnDownswing, .hipPeakAngularVelocity, .hipTiltRange, .hipSwayIndicator, .hipTurnAtImpact: .hip
        case .hipToWristLag: .sequence
        }
    }

    public var unit: MetricUnit {
        switch self {
        case .backswingDuration, .downswingDuration, .swingDuration: .seconds
        case .tempoRatio, .strokeBalance: .ratio
        case .peakWristAngularVelocity, .forearmSpeedAtImpact, .headPeakAngularVelocity, .hipPeakAngularVelocity: .degreesPerSecond
        case .peakWristSpeed: .metersPerSecond
        case .peakWristAcceleration, .hipSwayIndicator: .g
        case .headStability: .score
        case .hipToWristLag: .milliseconds
        default: .degrees
        }
    }

    public var displayName: String {
        switch self {
        case .backswingDuration: "Backswing time"
        case .downswingDuration: "Downswing time"
        case .swingDuration: "Swing time"
        case .tempoRatio: "Tempo"
        case .peakWristAngularVelocity: "Peak wrist rotation rate"
        case .wristRotationBackswing: "Forearm rotation, backswing"
        case .wristRotationDownswing: "Forearm rotation, downswing"
        case .peakWristSpeed: "Peak wrist speed"
        case .peakWristAcceleration: "Peak wrist acceleration"
        case .swingPlaneAngle: "Hand plane angle"
        case .planeDeviation: "Plane deviation"
        case .followThroughRotation: "Follow-through rotation"
        case .wristRotationAtImpact: "Forearm roll at impact"
        case .forearmSpeedAtImpact: "Forearm speed at impact"
        case .strokeBalance: "Through to back"
        case .headYawRange: "Head turn range"
        case .headPitchRange: "Head nod range"
        case .headRollRange: "Head tilt range"
        case .headPeakRotationAtImpact: "Head rotation at impact"
        case .headPeakAngularVelocity: "Peak head rotation rate"
        case .headStability: "Head stability"
        case .hipTurnBackswing: "Hip turn, backswing"
        case .hipTurnDownswing: "Hip turn, downswing"
        case .hipPeakAngularVelocity: "Peak hip rotation rate"
        case .hipTiltRange: "Hip tilt range"
        case .hipSwayIndicator: "Hip sway indicator"
        case .hipTurnAtImpact: "Hip turn at impact"
        case .hipToWristLag: "Hips lead wrist by"
        }
    }

    public func formatted(_ value: Double) -> String {
        switch unit {
        case .seconds: String(format: "%.2f s", value)
        case .ratio: String(format: "%.1f : 1", value)
        // Small angles, such as plane deviation, would all read 0°.
        case .degrees: String(format: abs(value) < 9.95 ? "%.1f°" : "%.0f°", value)
        case .degreesPerSecond: String(format: "%.0f°/s", value)
        case .metersPerSecond: String(format: "%.1f m/s", value)
        case .g: String(format: "%.2f g", value)
        case .score: String(format: "%.0f%%", value)
        case .milliseconds: String(format: "%.0f ms", value)
        }
    }
}

/// A metric that was actually produced. Unavailable metrics are absent, never zero.
public struct Metric: Codable, Sendable, Hashable, Identifiable {
    public var kind: MetricKind
    public var value: Double
    public var provenance: MetricProvenance
    /// 0...1
    public var confidence: Double
    public var sources: [SensorSource]
    public var id: MetricKind { kind }

    public init(kind: MetricKind, value: Double, provenance: MetricProvenance, confidence: Double, sources: [SensorSource]) {
        self.kind = kind
        self.value = value
        self.provenance = provenance
        self.confidence = min(1, max(0, confidence))
        self.sources = sources
    }
}
