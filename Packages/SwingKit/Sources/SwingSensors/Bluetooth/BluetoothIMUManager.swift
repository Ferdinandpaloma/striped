#if os(iOS)
import CoreBluetooth
import Foundation
import Observation
import SwingCore

/// Pairing state for the Devices screen. `startScan()` is what may show the Bluetooth prompt, so call it
/// only from a pairing screen the golfer opened.
@MainActor @Observable
public final class BluetoothIMUManager {
    /// Shared with the sources made by `HardwareSensors`.
    public static let shared = BluetoothIMUManager()

    public private(set) var isScanning = false
    /// Nearby supported sensors, strongest signal first.
    public private(set) var discovered: [DiscoveredIMU] = []
    /// Paired sensors by arm.
    public private(set) var remembered: [SensorSource: RememberedIMU] = [:]
    /// Why Bluetooth cannot be used, with a next step; nil when there is no problem.
    public private(set) var problem: String?
    public var supportedSensorNames: [String] { central.adapters.map(\.displayName) }

    @ObservationIgnored let central: BluetoothIMUCentral

    public init(adapters: [any BluetoothIMUAdapter] = [SwingwrightGenericIMU()], defaults: UserDefaults = .standard) {
        central = BluetoothIMUCentral(adapters: adapters, store: RememberedIMUStore(defaults: defaults))
        let updates = central.snapshots.stream()
        Task { [weak self] in
            for await snapshot in updates { self?.apply(snapshot) }
        }
        central.activateIfRemembered()
    }

    public func startScan() { central.setScanning(true) }
    public func stopScan() { central.setScanning(false) }
    /// Replaces any sensor already paired to that arm. `arm` must be one of the external arm sources.
    public func pair(_ sensor: DiscoveredIMU, arm: SensorSource) {
        guard arm == .externalLeadArm || arm == .externalTrailArm else { return }
        central.pair(sensor, arm: arm)
    }
    public func forget(arm: SensorSource) { central.forget(arm) }

    private func apply(_ snapshot: BluetoothIMUCentral.Snapshot) {
        isScanning = snapshot.isScanning
        discovered = snapshot.discovered.sorted { $0.signalStrength > $1.signalStrength }
        remembered = snapshot.remembered
        problem = snapshot.radio.problem
    }
}

extension CBManagerState {
    var label: String {
        switch self {
        case .poweredOn: "On"
        case .poweredOff: "Off"
        case .unauthorized: "Not allowed"
        case .unsupported: "Not supported"
        case .resetting: "Restarting"
        default: "Not in use"
        }
    }

    var problem: String? {
        switch self {
        case .poweredOff: "Turn on Bluetooth in Settings or Control Center."
        case .unauthorized: "Allow Bluetooth for Swingwright in Settings > Privacy & Security."
        case .unsupported: "Bluetooth sensors are not available on this device."
        default: nil
        }
    }
}
#endif
