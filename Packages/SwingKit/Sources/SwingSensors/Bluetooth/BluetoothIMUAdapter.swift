import Foundation
import SwingCore

/// Teaches the app to read one kind of Bluetooth LE motion sensor.
///
/// To support a product, implement this from the manufacturer's published GATT documentation and add the
/// adapter to `BluetoothIMUManager`. Adapters are stateless; connection handling, clock alignment,
/// timestamp unwrapping and orientation filtering happen elsewhere.
public protocol BluetoothIMUAdapter: Sendable {
    /// Stored with remembered sensors. Never change it once released.
    var id: String { get }
    var displayName: String { get }
    /// Must be present in the advertisement, since scanning filters on it.
    var serviceUUID: String { get }
    /// Characteristic that notifies with motion data.
    var dataCharacteristicUUID: String { get }
    /// Characteristic that accepts `startCommand` and `stopCommand`, if the sensor has one.
    var controlCharacteristicUUID: String? { get }
    var startCommand: Data? { get }
    var stopCommand: Data? { get }
    /// Seconds after which the sensor's timestamp wraps to zero; nil when it never does.
    var timestampPeriod: TimeInterval? { get }
    /// Converts one notification to SI-style units (see `IMUReading`), oldest reading first.
    func parse(_ data: Data) throws -> [IMUReading]
}

/// Reference adapter for the open "Swingwright generic IMU" profile, version 1.
///
/// This profile is this project's own definition, intended for DIY sensors (for example an ESP32 or nRF52 with a
/// six-axis IMU). It is not the protocol of any commercial product.
///
/// - Service `D153D0BE-68F9-40EC-B697-53BAF6674083`, included in the advertisement.
/// - Data characteristic `06ABDC7C-E664-405C-B6CC-FDF0BB3F6217`: notify.
/// - Control characteristic `DCFBBCE4-6CA5-45D4-95B6-41800A4B1187`: write with response.
///   `01 rr rr` starts streaming at `rrrr` Hz (UInt16); `00` stops.
/// - Battery level: optional standard Battery Service (180F / 2A19).
///
/// Data notification, little-endian:
///
/// | Offset | Type | Meaning |
/// |---|---|---|
/// | 0 | UInt8 | Version, 1 |
/// | 1 | UInt8 | Flags. Bit 0: each sample ends with a quaternion. Other bits 0 |
/// | 2 | UInt8 | Sample count, 1 or more |
/// | 3 | UInt8 | Reserved, 0 |
/// | 4 | UInt32 | Time of the first sample, microseconds, wrapping |
/// | 8 | UInt16 | Interval between samples, microseconds |
/// | 10 | samples | 12 bytes each, or 20 with quaternion |
///
/// Sample: gyro x, y, z as Int16 at 1/16 °/s; accelerometer x, y, z as Int16 at 1/2048 g (specific force, +1 g on
/// the upward axis at rest); optional quaternion w, x, y, z as Int16 at 1/16384, sensor → reference with Z up.
/// Axes are right-handed. 100 Hz or more is recommended.
public struct SwingwrightGenericIMU: BluetoothIMUAdapter {
    public static let requestedRate: UInt16 = 100
    private static let headerLength = 10

    public let id = "swingwright.generic-imu.v1"
    public let displayName = "Swingwright generic IMU"
    public let serviceUUID = "D153D0BE-68F9-40EC-B697-53BAF6674083"
    public let dataCharacteristicUUID = "06ABDC7C-E664-405C-B6CC-FDF0BB3F6217"
    public let controlCharacteristicUUID: String? = "DCFBBCE4-6CA5-45D4-95B6-41800A4B1187"
    public var startCommand: Data? { Data([1, UInt8(Self.requestedRate & 0xFF), UInt8(Self.requestedRate >> 8)]) }
    public let stopCommand: Data? = Data([0])
    public let timestampPeriod: TimeInterval? = 4294.967296

    public init() {}

    public func parse(_ data: Data) throws -> [IMUReading] {
        let bytes = [UInt8](data)
        guard bytes.count >= Self.headerLength, bytes[0] == 1 else {
            throw SwingError.corruptData("Unsupported sensor data format.")
        }
        let hasAttitude = bytes[1] & 1 == 1
        let count = Int(bytes[2])
        let stride = hasAttitude ? 20 : 12
        guard count > 0, bytes.count == Self.headerLength + count * stride else {
            throw SwingError.corruptData("Incomplete sensor data.")
        }
        guard count == 1 || bytes[8] != 0 || bytes[9] != 0 else {
            throw SwingError.corruptData("Sensor data has no sample interval.")
        }
        func u16(_ i: Int) -> UInt16 { UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8 }
        func value(_ i: Int, _ scale: Double) -> Double { Double(Int16(bitPattern: u16(i))) / scale }
        let start = Double(UInt32(u16(4)) | UInt32(u16(6)) << 16) * 1e-6
        let interval = Double(u16(8)) * 1e-6
        return try (0..<count).map { n in
            let p = Self.headerLength + n * stride
            let attitude = hasAttitude ? Quaternion(w: value(p + 12, 16384), x: value(p + 14, 16384),
                                                    y: value(p + 16, 16384), z: value(p + 18, 16384)) : nil
            if let q = attitude, abs(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z - 1) > 0.1 {
                throw SwingError.corruptData("Sensor orientation is not valid.")
            }
            return IMUReading(
                timestamp: start + Double(n) * interval,
                rotationRate: Vector3(value(p, 16), value(p + 2, 16), value(p + 4, 16)) * (.pi / 180),
                specificForce: Vector3(value(p + 6, 2048), value(p + 8, 2048), value(p + 10, 2048)),
                attitude: attitude?.normalized)
        }
    }
}

/// Tells an occasional damaged packet from a sensor that cannot be read.
struct PacketHealth: Sendable, Equatable {
    /// Consecutive unreadable packets before the sensor counts as failed.
    static let limit = 10
    private(set) var received = 0
    private(set) var malformed = 0
    private var run = 0
    var hasFailed: Bool { run >= Self.limit }

    mutating func record(isReadable: Bool) {
        received += 1
        if isReadable { run = 0 } else { run += 1; malformed += 1 }
    }
}

/// A paired sensor, stored on this device.
public struct RememberedIMU: Codable, Sendable, Hashable, Identifiable {
    /// CoreBluetooth identifier, valid only on this iPhone.
    public var id: UUID
    public var name: String
    public var adapterID: String
    public var arm: SensorSource
}

public struct DiscoveredIMU: Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var adapterID: String
    /// dBm; closer to zero is nearer.
    public var signalStrength: Int
}

struct RememberedIMUStore: @unchecked Sendable { // UserDefaults is documented as thread-safe.
    private static let key = "swingwright.remembered-imus"
    let defaults: UserDefaults

    func load() -> [SensorSource: RememberedIMU] {
        guard let data = defaults.data(forKey: Self.key),
              let list = try? JSONDecoder().decode([RememberedIMU].self, from: data) else { return [:] }
        return Dictionary(list.map { ($0.arm, $0) }) { $1 }
    }

    func save(_ sensors: [SensorSource: RememberedIMU]) {
        defaults.set(try? JSONEncoder().encode(sensors.values.sorted { $0.arm.rawValue < $1.arm.rawValue }), forKey: Self.key)
    }
}
