#if os(iOS)
import CoreBluetooth
import Foundation
import SwingCore

/// An external Bluetooth motion sensor worn on one arm.
public final class BluetoothIMUSource: MotionSource, @unchecked Sendable {
    public let source: SensorSource
    /// Shortest plausible BLE notification delay.
    private static let nominalLatency: TimeInterval = 0.015

    private let central: BluetoothIMUCentral
    private let stream: LocalMotionStream
    /// Confines `filter`, `unwrapper`, `snapshot` and `wasReady`.
    private let queue: DispatchQueue
    private var filter = OrientationFilter()
    private var unwrapper: TimestampUnwrapper?
    private var snapshot = BluetoothIMUCentral.Snapshot()
    private var wasReady = false
    private var observer: Task<Void, Never>?

    @MainActor public convenience init(arm: SensorSource) { self.init(arm: arm, manager: .shared) }

    /// - Parameter arm: `.externalLeadArm` or `.externalTrailArm`.
    @MainActor public init(arm: SensorSource, manager: BluetoothIMUManager) {
        precondition(arm == .externalLeadArm || arm == .externalTrailArm, "Only arm sensors are external")
        source = arm
        central = manager.central
        queue = DispatchQueue(label: "swingwright.imu.\(arm.rawValue)", qos: .userInitiated)
        stream = LocalMotionStream(status: DeviceStatus(source: arm, state: .disconnected),
                                   alignment: .init(nominalLatency: Self.nominalLatency))
        central.onReadings(arm) { [weak self] readings, arrival in
            guard let self else { return }
            queue.async { self.receive(readings, arrival: arrival) }
        }
        let updates = central.snapshots.stream()
        observer = Task { [weak self] in
            for await next in updates {
                guard let self else { return }
                queue.async { self.apply(next) }
            }
        }
    }

    deinit { observer?.cancel() }

    public func statusUpdates() -> AsyncStream<DeviceStatus> { stream.status.stream() }
    public func batches() -> AsyncStream<MotionBatch> { stream.batches.stream() }
    public func clockOffset() async -> ClockOffset { stream.clockOffset }
    /// Prompts only when a sensor is already paired.
    public func prepare() async { central.activateIfRemembered() }

    /// Succeeds when a paired sensor is out of range; recording begins when it connects.
    public func start(_ config: WatchSessionConfig) async throws {
        try queue.sync {
            guard snapshot.remembered[source] != nil, snapshot.radio != .unsupported else {
                throw SwingError.sensorUnavailable(source)
            }
            if CBCentralManager.authorization == .denied || CBCentralManager.authorization == .restricted {
                throw SwingError.permissionDenied(CBManagerState.unauthorized.problem ?? "")
            }
            resetDecoding()
            stream.begin(sessionID: config.sessionID)
            central.setStreaming(true, arm: source)
            refreshStatus()
        }
    }

    public func pause() async {
        queue.sync {
            guard stream.isCollecting else { return }
            central.setStreaming(false, arm: source)
            stream.pause()
            refreshStatus()
        }
    }

    public func resume() async {
        queue.sync {
            guard stream.isActive, !stream.isCollecting else { return }
            resetDecoding()
            stream.resume()
            central.setStreaming(true, arm: source)
            refreshStatus()
        }
    }

    public func stop() async {
        queue.sync {
            guard stream.isActive else { return }
            central.setStreaming(false, arm: source)
            stream.end()
            refreshStatus()
        }
    }

    public func diagnostics() async -> [DiagnosticItem] {
        let counters = central.counters(source)
        return queue.sync {
            var items: [DiagnosticItem] = [
                .init("Bluetooth", snapshot.radio.label),
                .init("Paired sensor name", snapshot.remembered[source]?.name ?? "None"),
            ]
            guard snapshot.remembered[source] != nil else { return items }
            items += stream.diagnosticItems
            items.append(.init("Packets", "\(counters.packets.received)"))
            items.append(.init("Unreadable packets", "\(counters.packets.malformed)"))
            items.append(.init("Disconnections", "\(counters.disconnections)"))
            if counters.attempt > 0 { items.append(.init("Reconnect attempts", "\(counters.attempt)")) }
            items.append(.init("Last error", counters.lastError ?? "None"))
            return items
        }
    }

    /// Known without creating a central manager, which would prompt.
    private static var hasBluetooth: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    // MARK: On `queue`

    private func resetDecoding() {
        filter.reset()
        let adapter = central.adapters.first { $0.id == snapshot.remembered[source]?.adapterID }
        unwrapper = adapter?.timestampPeriod.map { TimestampUnwrapper(period: $0) }
    }

    private func receive(_ readings: [IMUReading], arrival: TimeInterval) {
        for var reading in readings {
            if unwrapper != nil { reading.timestamp = unwrapper!.unwrap(reading.timestamp) }
            if let (_, state) = stream.append(filter.process(reading), arrival: arrival) { refreshStatus(state) }
        }
    }

    private func apply(_ next: BluetoothIMUCentral.Snapshot) {
        snapshot = next
        let isReady = next.links[source] == .ready
        if isReady, !wasReady, stream.isActive {
            // The sensor may have rebooted.
            resetDecoding()
            stream.reconnected()
        }
        wasReady = isReady
        refreshStatus()
    }

    private func refreshStatus(_ state: SampleBatcher? = nil) {
        let sensor = snapshot.remembered[source]
        let link = snapshot.links[source] ?? .none
        let isCollecting = stream.isCollecting
        stream.updateStatus {
            $0.name = sensor?.name
            $0.batteryLevel = snapshot.battery[source]
            $0.detail = nil
            if state == nil, !isCollecting || link != .ready { $0.sampleRate = nil }
            guard Self.hasBluetooth, snapshot.radio != .unsupported else {
                $0.state = .unsupported
                $0.detail = CBManagerState.unsupported.problem
                return
            }
            guard sensor != nil else {
                $0.state = .disconnected
                $0.detail = "Optional. Pair a supported Bluetooth sensor to use it."
                return
            }
            if let problem = snapshot.radio.problem {
                $0.state = snapshot.radio == .unauthorized ? .permissionDenied : .disconnected
                $0.detail = problem
                return
            }
            switch link {
            case .none:
                $0.state = .disconnected
            case .connecting:
                $0.state = isCollecting ? .reconnecting : .disconnected
                $0.detail = "Looking for the sensor. Check that it is charged, switched on and nearby."
            case .failed(let message):
                $0.state = .failed(message)
                $0.detail = message
            case .ready:
                $0.state = isCollecting ? .streaming : .ready
                if let state {
                    $0.sampleRate = state.observedRate?.rounded()
                    if state.attitude.isBadFit { $0.detail = "The sensor's orientation does not agree with gravity." }
                }
            }
        }
    }
}
#endif
