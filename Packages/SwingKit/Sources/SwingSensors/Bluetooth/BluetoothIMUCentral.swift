#if os(iOS)
import CoreBluetooth
import Foundation
import SwingCore

/// Owns CoreBluetooth on a private queue so motion data never waits for the main thread.
///
/// The central manager, whose creation triggers the Bluetooth prompt, is made only by `activate()`.
final class BluetoothIMUCentral: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    enum LinkState: Sendable, Equatable { case none, connecting, ready, failed(String) }

    struct Snapshot: Sendable, Equatable {
        var radio = CBManagerState.unknown
        var isScanning = false
        var discovered: [DiscoveredIMU] = []
        var remembered: [SensorSource: RememberedIMU] = [:]
        var links: [SensorSource: LinkState] = [:]
        var battery: [SensorSource: Double] = [:]
    }

    /// Counters for the diagnostics screen. Not in `Snapshot`, which is published on every change.
    struct Counters: Sendable {
        var packets = PacketHealth()
        var disconnections = 0
        var attempt = 0
        var lastError: String?
    }

    private struct Link {
        var peripheral: CBPeripheral
        var adapter: any BluetoothIMUAdapter
        var control: CBCharacteristic?
        var reconnection = ReconnectionMachine()
        var lastData: TimeInterval?
        var packets = PacketHealth()
    }

    private static let stallLimit: TimeInterval = 3
    private let batteryService = CBUUID(string: "180F")
    private let batteryLevel = CBUUID(string: "2A19")

    let queue = DispatchQueue(label: "swingwright.bluetooth-imu", qos: .userInitiated)
    let snapshots: Broadcaster<Snapshot>
    let adapters: [any BluetoothIMUAdapter]
    private let store: RememberedIMUStore
    private let ticker = Ticker()

    // Confined to `queue`.
    private var central: CBCentralManager?
    private var wantsScan = false
    private var links: [SensorSource: Link] = [:]
    private var streaming: Set<SensorSource> = []
    private var handlers: [SensorSource: @Sendable ([IMUReading], TimeInterval) -> Void] = [:]
    private var snapshot: Snapshot
    private var disconnections: [SensorSource: Int] = [:]
    private var errors: [SensorSource: String] = [:]

    init(adapters: [any BluetoothIMUAdapter], store: RememberedIMUStore) {
        self.adapters = adapters
        self.store = store
        snapshot = Snapshot(remembered: store.load())
        snapshots = Broadcaster(replaysLatest: true, initial: snapshot)
        super.init()
    }

    func onReadings(_ arm: SensorSource, _ handler: @escaping @Sendable ([IMUReading], TimeInterval) -> Void) {
        queue.async { self.handlers[arm] = handler }
    }

    func activate() {
        queue.async { [self] in
            if central == nil { central = CBCentralManager(delegate: self, queue: queue) }
        }
    }

    /// Reconnects to paired sensors at launch without prompting anyone who never paired one.
    func activateIfRemembered() {
        queue.async { [self] in if !snapshot.remembered.isEmpty { activate() } }
    }

    func setScanning(_ enabled: Bool) {
        if enabled { activate() }
        queue.async { [self] in
            wantsScan = enabled
            if enabled { snapshot.discovered = [] }
            updateScan()
        }
    }

    func pair(_ sensor: DiscoveredIMU, arm: SensorSource) {
        queue.async { [self] in
            for (other, existing) in snapshot.remembered where existing.id == sensor.id || other == arm { drop(other) }
            snapshot.remembered[arm] = RememberedIMU(id: sensor.id, name: sensor.name, adapterID: sensor.adapterID, arm: arm)
            store.save(snapshot.remembered)
            connect(arm)
            publish()
        }
    }

    func forget(_ arm: SensorSource) {
        queue.async { [self] in
            drop(arm)
            store.save(snapshot.remembered)
            publish()
        }
    }

    func setStreaming(_ enabled: Bool, arm: SensorSource) {
        queue.async { [self] in
            if enabled { streaming.insert(arm) } else { streaming.remove(arm) }
            links[arm]?.lastData = enabled ? uptime() : nil
            sendCommand(arm)
            updateTicker()
        }
    }

    func counters(_ arm: SensorSource) -> Counters {
        queue.sync {
            var result = Counters(disconnections: disconnections[arm] ?? 0, lastError: errors[arm])
            if let link = links[arm] {
                result.packets = link.packets
                switch link.reconnection.state {
                case .waiting(let attempt, _), .attempting(let attempt, _): result.attempt = attempt
                default: break
                }
            }
            return result
        }
    }

    // MARK: On `queue`

    private func publish() { if snapshot != snapshots.current { snapshots.send(snapshot) } }

    private func adapter(_ id: String) -> (any BluetoothIMUAdapter)? { adapters.first { $0.id == id } }

    private func arm(of peripheral: CBPeripheral) -> SensorSource? {
        links.first { $0.value.peripheral.identifier == peripheral.identifier }?.key
    }

    private func drop(_ arm: SensorSource) {
        if let link = links.removeValue(forKey: arm) { central?.cancelPeripheralConnection(link.peripheral) }
        snapshot.remembered[arm] = nil
        snapshot.links[arm] = nil
        snapshot.battery[arm] = nil
        disconnections[arm] = nil
        errors[arm] = nil
        updateTicker()
    }

    private func updateScan() {
        guard let central, central.state == .poweredOn else { return }
        if wantsScan, !central.isScanning {
            central.scanForPeripherals(withServices: adapters.map { CBUUID(string: $0.serviceUUID) })
        } else if !wantsScan, central.isScanning {
            central.stopScan()
        }
        snapshot.isScanning = wantsScan
        publish()
    }

    private func connect(_ arm: SensorSource) {
        guard let central, central.state == .poweredOn, let sensor = snapshot.remembered[arm] else { return }
        guard let adapter = adapter(sensor.adapterID),
              let peripheral = links[arm]?.peripheral ?? central.retrievePeripherals(withIdentifiers: [sensor.id]).first else {
            snapshot.links[arm] = .failed("This sensor can no longer be found. Forget it and pair again.")
            return publish()
        }
        if links[arm] == nil { links[arm] = Link(peripheral: peripheral, adapter: adapter) }
        peripheral.delegate = self
        snapshot.links[arm] = .connecting
        // Stays pending until the sensor is in range.
        central.connect(peripheral)
        publish()
    }

    private func sendCommand(_ arm: SensorSource) {
        guard let link = links[arm], let control = link.control,
              let command = streaming.contains(arm) ? link.adapter.startCommand : link.adapter.stopCommand else { return }
        link.peripheral.writeValue(command, for: control, type: control.properties.contains(.write) ? .withResponse : .withoutResponse)
    }

    private func updateTicker() {
        if streaming.isEmpty, !links.values.contains(where: { $0.reconnection.isRecovering }) {
            ticker.stop()
        } else {
            ticker.start(every: 0.5, on: queue) { [weak self] in self?.tick() }
        }
    }

    private func tick() {
        let now = uptime()
        for arm in links.keys {
            if streaming.contains(arm), snapshot.links[arm] == .ready, let last = links[arm]?.lastData,
               now - last > Self.stallLimit, let peripheral = links[arm]?.peripheral {
                links[arm]?.lastData = nil
                central?.cancelPeripheralConnection(peripheral) // didDisconnect starts recovery
            }
            if links[arm]?.reconnection.poll(now: now) == true { connect(arm) }
        }
    }

    private func lost(_ peripheral: CBPeripheral, failedAttempt: Bool, error: (any Error)?) {
        guard let arm = arm(of: peripheral) else { return }
        if !failedAttempt { disconnections[arm, default: 0] += 1 }
        if let error { errors[arm] = error.localizedDescription }
        let now = uptime()
        links[arm]?.control = nil
        if failedAttempt { links[arm]?.reconnection.attemptFailed(now: now) }
        links[arm]?.reconnection.lost(now: now)
        snapshot.links[arm] = .connecting
        publish()
        updateTicker()
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        snapshot.radio = central.state
        if central.state == .poweredOn {
            for arm in snapshot.remembered.keys { connect(arm) }
            updateScan()
        } else {
            for arm in links.keys { links[arm]?.control = nil; links[arm]?.reconnection.stop(); snapshot.links[arm] = LinkState.none }
            links = [:]
            snapshot.isScanning = false
            updateTicker()
        }
        publish()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        guard let adapter = adapters.first(where: { services.contains(CBUUID(string: $0.serviceUUID)) }) else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? adapter.displayName
        let found = DiscoveredIMU(id: peripheral.identifier, name: name, adapterID: adapter.id, signalStrength: RSSI.intValue)
        if let i = snapshot.discovered.firstIndex(where: { $0.id == found.id }) { snapshot.discovered[i] = found }
        else { snapshot.discovered.append(found) }
        publish()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let arm = arm(of: peripheral), let link = links[arm] else { return central.cancelPeripheralConnection(peripheral) }
        peripheral.discoverServices([CBUUID(string: link.adapter.serviceUUID), batteryService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        lost(peripheral, failedAttempt: true, error: error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        lost(peripheral, failedAttempt: false, error: error)
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard let arm = arm(of: peripheral), let adapter = links[arm]?.adapter else { return }
        if let error { return retry(arm, peripheral, error) }
        guard peripheral.services?.contains(where: { $0.uuid == CBUUID(string: adapter.serviceUUID) }) == true else {
            snapshot.links[arm] = .failed("The sensor no longer offers motion data. Forget it and pair again.")
            return publish()
        }
        for service in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: service) }
    }

    /// A connection that broke during setup never reports itself as ready, so start over. `didDisconnect` schedules it.
    private func retry(_ arm: SensorSource, _ peripheral: CBPeripheral, _ error: any Error) {
        errors[arm] = error.localizedDescription
        central?.cancelPeripheralConnection(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        guard let arm = arm(of: peripheral), let adapter = links[arm]?.adapter else { return }
        if let error, service.uuid == CBUUID(string: adapter.serviceUUID) { return retry(arm, peripheral, error) }
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == batteryLevel {
                peripheral.readValue(for: characteristic)
                if characteristic.properties.contains(.notify) { peripheral.setNotifyValue(true, for: characteristic) }
            } else if characteristic.uuid == CBUUID(string: adapter.dataCharacteristicUUID) {
                peripheral.setNotifyValue(true, for: characteristic)
            } else if let id = adapter.controlCharacteristicUUID, characteristic.uuid == CBUUID(string: id) {
                links[arm]?.control = characteristic
                sendCommand(arm)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard let arm = arm(of: peripheral), let adapter = links[arm]?.adapter,
              characteristic.uuid == CBUUID(string: adapter.dataCharacteristicUUID) else { return }
        if let error {
            snapshot.links[arm] = .failed(error.localizedDescription)
        } else if characteristic.isNotifying {
            links[arm]?.reconnection.connected()
            links[arm]?.lastData = uptime()
            snapshot.links[arm] = .ready
        }
        publish()
        updateTicker()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard let arm = arm(of: peripheral), let data = characteristic.value, let adapter = links[arm]?.adapter else { return }
        if characteristic.uuid == batteryLevel {
            if let level = data.first { snapshot.battery[arm] = min(1, Double(level) / 100); publish() }
        } else if characteristic.uuid == CBUUID(string: adapter.dataCharacteristicUUID) {
            let now = uptime()
            links[arm]?.lastData = now
            guard streaming.contains(arm) else { return }
            do {
                let readings = try adapter.parse(data)
                links[arm]?.packets.record(isReadable: true)
                if snapshot.links[arm] != .ready { snapshot.links[arm] = .ready; publish() }
                handlers[arm]?(readings, now)
            } catch {
                links[arm]?.packets.record(isReadable: false)
                errors[arm] = error.localizedDescription
                if links[arm]?.packets.hasFailed == true {
                    snapshot.links[arm] = .failed(error.localizedDescription)
                    publish()
                }
            }
        }
    }
}
#endif
