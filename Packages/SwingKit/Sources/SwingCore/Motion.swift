import Foundation
import simd

public enum SensorSource: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case watch, headphones, phone, externalLeadArm, externalTrailArm
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .watch: "Apple Watch"
        case .headphones: "Headphones"
        case .phone: "iPhone"
        case .externalLeadArm: "Lead arm sensor"
        case .externalTrailArm: "Trail arm sensor"
        }
    }
}

/// One fused motion reading. `timestamp` is monotonic seconds (since boot) in the clock of the
/// device that produced it until a `MotionSource` maps it to the iPhone clock.
public struct MotionSample: Codable, Sendable, Hashable {
    public var timestamp: TimeInterval
    /// Device → reference (Z up).
    public var attitude: Quaternion
    /// rad/s, device frame.
    public var rotationRate: Vector3
    /// Gravity-free acceleration in g, device frame.
    public var userAcceleration: Vector3
    /// Gravity direction in g, device frame.
    public var gravity: Vector3

    public init(timestamp: TimeInterval, attitude: Quaternion, rotationRate: Vector3,
                userAcceleration: Vector3, gravity: Vector3) {
        self.timestamp = timestamp
        self.attitude = attitude
        self.rotationRate = rotationRate
        self.userAcceleration = userAcceleration
        self.gravity = gravity
    }

    public var rotationRateMagnitude: Double { simd_length(rotationRate) }
    public var accelerationMagnitude: Double { simd_length(userAcceleration) }
}

/// Ordered samples from one source. `sequence` increments per batch so gaps are detectable.
public struct MotionBatch: Codable, Sendable, Hashable {
    public var sessionID: UUID
    public var source: SensorSource
    public var sequence: Int
    public var samples: [MotionSample]
    /// Wall-clock time minus sender monotonic time; coarse clock-sync fallback for offline imports.
    public var wallClockOffset: TimeInterval?
    public var isSimulated: Bool

    public init(sessionID: UUID, source: SensorSource, sequence: Int, samples: [MotionSample],
                wallClockOffset: TimeInterval? = nil, isSimulated: Bool = false) {
        self.sessionID = sessionID
        self.source = source
        self.sequence = sequence
        self.samples = samples
        self.wallClockOffset = wallClockOffset
        self.isSimulated = isSimulated
    }
}

/// A contiguous-in-time capture from several sensors on one common (iPhone) clock.
public struct MotionCapture: Codable, Sendable, Hashable {
    public var streams: [SensorSource: [MotionSample]]
    public init(streams: [SensorSource: [MotionSample]] = [:]) { self.streams = streams }

    public subscript(source: SensorSource) -> [MotionSample] { streams[source] ?? [] }

    public func clipped(to range: ClosedRange<TimeInterval>) -> MotionCapture {
        MotionCapture(streams: streams.mapValues { $0.filter { range.contains($0.timestamp) } }
            .filter { !$0.value.isEmpty })
    }
}

public enum SwingError: Error, LocalizedError, Sendable, Equatable {
    case sensorUnavailable(SensorSource)
    case permissionDenied(String)
    case calibrationFailed(String)
    case storage(String)
    case connectivity(String)
    case corruptData(String)
    case invalidState(String)

    public var errorDescription: String? {
        switch self {
        case .sensorUnavailable(let s): "\(s.displayName) motion is not available."
        case .permissionDenied(let m), .calibrationFailed(let m), .storage(let m),
             .connectivity(let m), .corruptData(let m), .invalidState(let m): m
        }
    }
}
