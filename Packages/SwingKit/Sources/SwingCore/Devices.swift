import Foundation

public enum ConnectionState: Codable, Sendable, Hashable {
    /// Hardware or OS cannot provide this sensor.
    case unsupported
    /// User must grant access.
    case needsPermission
    case permissionDenied
    case disconnected
    /// Connected or reachable, not streaming.
    case ready
    case streaming
    /// Was streaming; trying to recover.
    case reconnecting
    case failed(String)

    public var displayName: String {
        switch self {
        case .unsupported: "Not supported"
        case .needsPermission: "Permission needed"
        case .permissionDenied: "Permission denied"
        case .disconnected: "Not connected"
        case .ready: "Ready"
        case .streaming: "Recording"
        case .reconnecting: "Reconnecting"
        case .failed: "Error"
        }
    }
    public var isUsable: Bool { self == .ready || self == .streaming }
}

public struct DeviceStatus: Codable, Sendable, Hashable, Identifiable {
    public var source: SensorSource
    public var state: ConnectionState
    public var name: String?
    /// Observed Hz while streaming.
    public var sampleRate: Double?
    /// 0...1
    public var batteryLevel: Double?
    /// User-facing troubleshooting text.
    public var detail: String?
    public var isSimulated: Bool
    public var id: SensorSource { source }

    public init(source: SensorSource, state: ConnectionState, name: String? = nil, sampleRate: Double? = nil,
                batteryLevel: Double? = nil, detail: String? = nil, isSimulated: Bool = false) {
        self.source = source; self.state = state; self.name = name; self.sampleRate = sampleRate
        self.batteryLevel = batteryLevel; self.detail = detail; self.isSimulated = isSimulated
    }
}

/// Address-position baseline for one sensor.
public struct SensorCalibration: Codable, Sendable, Hashable, Identifiable {
    public var source: SensorSource
    public var date: Date
    /// Device → reference at address.
    public var addressAttitude: Quaternion
    /// Rotates device-frame vectors into the body frame: +Z up along gravity, X/Y horizontal at address.
    public var deviceToBody: Quaternion
    /// Mean gyro reading while still, rad/s, device frame.
    public var gyroBias: Vector3
    /// RMS rotation rate while still, rad/s; lower is better.
    public var stillness: Double
    /// 0...1
    public var quality: Double
    public var id: SensorSource { source }

    public init(source: SensorSource, date: Date, addressAttitude: Quaternion, deviceToBody: Quaternion,
                gyroBias: Vector3, stillness: Double, quality: Double) {
        self.source = source; self.date = date; self.addressAttitude = addressAttitude
        self.deviceToBody = deviceToBody; self.gyroBias = gyroBias; self.stillness = stillness; self.quality = quality
    }
}

/// `phoneTime = deviceTime + offset`
public struct ClockOffset: Codable, Sendable, Hashable {
    public var offset: TimeInterval
    /// Half round-trip bound, seconds.
    public var uncertainty: TimeInterval
    public init(offset: TimeInterval, uncertainty: TimeInterval) { self.offset = offset; self.uncertainty = uncertainty }
    public static let zero = ClockOffset(offset: 0, uncertainty: 0)
}
