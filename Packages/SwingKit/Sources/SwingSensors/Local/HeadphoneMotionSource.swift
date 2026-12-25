#if os(iOS)
import AVFAudio
import CoreMotion
import Foundation
import SwingCore

/// Head orientation from AirPods or Beats with motion sensors. Orientation only, never position.
public final class HeadphoneMotionSource: NSObject, MotionSource, CMHeadphoneMotionManagerDelegate, @unchecked Sendable {
    public let source = SensorSource.headphones
    private static let stallLimit: TimeInterval = 3
    /// Shortest plausible Bluetooth audio-link sensor delay; applied only when clocks differ.
    private static let nominalLatency: TimeInterval = 0.06

    private let manager = CMHeadphoneMotionManager()
    private let motionQueue: OperationQueue
    /// Confines `isConnected`, `wantsMotion` and `reconnection`.
    private let queue = DispatchQueue(label: "swingwright.headphones")
    private let stream: LocalMotionStream
    private let ticker = Ticker()
    private var isConnected = false
    private var wantsMotion = false
    private var reconnection = ReconnectionMachine()

    public override init() {
        motionQueue = OperationQueue()
        motionQueue.name = "swingwright.headphones.samples"
        motionQueue.maxConcurrentOperationCount = 1
        motionQueue.qualityOfService = .userInitiated
        stream = LocalMotionStream(status: DeviceStatus(source: .headphones, state: .disconnected),
                                   alignment: .init(nominalLatency: Self.nominalLatency))
        super.init()
        manager.delegate = self
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            queue.async { self.refreshStatus() }
        }
        queue.async { [self] in
            if CMHeadphoneMotionManager.authorizationStatus() == .authorized { manager.startConnectionStatusUpdates() }
            refreshStatus()
        }
    }

    public func statusUpdates() -> AsyncStream<DeviceStatus> { stream.status.stream() }
    public func batches() -> AsyncStream<MotionBatch> { stream.batches.stream() }
    public func clockOffset() async -> ClockOffset { stream.clockOffset }

    public func prepare() async {
        guard manager.isDeviceMotionAvailable else { return }
        if CMHeadphoneMotionManager.authorizationStatus() == .notDetermined {
            // Core Motion has no request call: starting updates is what asks.
            manager.startDeviceMotionUpdates()
            for _ in 0..<300 where CMHeadphoneMotionManager.authorizationStatus() == .notDetermined {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { break }
            }
            queue.sync { if !wantsMotion { manager.stopDeviceMotionUpdates() } }
        }
        queue.sync {
            if CMHeadphoneMotionManager.authorizationStatus() == .authorized, !manager.isConnectionStatusActive {
                manager.startConnectionStatusUpdates()
            }
            refreshStatus()
        }
    }

    /// Succeeds without headphones connected; recording begins when they connect.
    public func start(_ config: WatchSessionConfig) async throws {
        guard manager.isDeviceMotionAvailable else { throw SwingError.sensorUnavailable(.headphones) }
        switch CMHeadphoneMotionManager.authorizationStatus() {
        case .denied, .restricted:
            throw SwingError.permissionDenied("Allow Motion & Fitness access in Settings to use headphone motion.")
        default: break
        }
        queue.sync {
            stream.begin(sessionID: config.sessionID)
            wantsMotion = true
            isConnected ? reconnection.connected() : reconnection.stop()
            startUpdates()
            ticker.start(every: 0.5, on: queue) { [weak self] in self?.tick() }
            refreshStatus()
        }
    }

    public func pause() async {
        queue.sync {
            guard stream.isCollecting else { return }
            wantsMotion = false
            manager.stopDeviceMotionUpdates()
            stream.pause()
            refreshStatus()
        }
    }

    public func resume() async {
        queue.sync {
            guard stream.isActive, !stream.isCollecting else { return }
            wantsMotion = true
            stream.resume()
            startUpdates()
            refreshStatus()
        }
    }

    public func stop() async {
        queue.sync {
            guard stream.isActive else { return }
            ticker.stop()
            wantsMotion = false
            manager.stopDeviceMotionUpdates()
            stream.end()
            reconnection.stop()
            refreshStatus()
        }
    }

    // MARK: Delegate

    public func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        queue.async { [self] in
            let wasConnected = isConnected
            isConnected = true
            if wantsMotion, !wasConnected {
                stream.reconnected()
                restartUpdates()
            }
            reconnection.connected()
            refreshStatus()
        }
    }

    public func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        queue.async { [self] in
            isConnected = false
            if wantsMotion { reconnection.lost(now: uptime()) }
            refreshStatus()
        }
    }

    // MARK: Updates (on `queue`)

    private func startUpdates() {
        manager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            guard let (_, state) = stream.append(MotionSample(motion), arrival: uptime()) else { return }
            queue.async { [self] in
                guard wantsMotion else { return }
                isConnected = true
                reconnection.connected()
                refreshStatus(state)
            }
        }
    }

    private func restartUpdates() {
        manager.stopDeviceMotionUpdates()
        startUpdates()
    }

    /// Connection events can be missed while suspended, so silence is also treated as a loss.
    private func tick() {
        guard wantsMotion else { return }
        let now = uptime()
        if isConnected, stream.silence(now: now) > Self.stallLimit {
            reconnection.lost(now: now)
            refreshStatus()
        }
        if reconnection.poll(now: now) { restartUpdates() }
    }

    private var routeName: String? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first {
            [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP].contains($0.portType)
        }?.portName
    }

    private func refreshStatus(_ state: SampleBatcher? = nil) {
        let authorization = CMHeadphoneMotionManager.authorizationStatus()
        let route = routeName
        stream.updateStatus {
            $0.name = route
            if state == nil { $0.sampleRate = nil }
            guard manager.isDeviceMotionAvailable else {
                $0.state = .unsupported
                $0.detail = "Headphone motion is not available on this device."
                return
            }
            switch authorization {
            case .notDetermined:
                $0.state = .needsPermission
                $0.detail = "Motion access is needed to read head rotation."
            case .denied, .restricted:
                $0.state = .permissionDenied
                $0.detail = "Turn on Motion & Fitness for Swingwright in Settings > Privacy & Security."
            default:
                if reconnection.isRecovering {
                    $0.state = .reconnecting
                    $0.detail = "Headphone motion stopped. Put the headphones back in your ears; recording resumes by itself."
                } else if !isConnected {
                    $0.state = .disconnected
                    $0.detail = route == nil
                        ? "Connect AirPods or Beats with motion sensors and wear them."
                        : "Waiting for motion data. Not all headphones have motion sensors; wear them to check."
                } else if wantsMotion {
                    $0.state = .streaming
                    if let state {
                        $0.sampleRate = state.observedRate?.rounded()
                        $0.detail = Self.detail(for: state)
                    }
                } else {
                    $0.state = .ready
                    $0.detail = nil
                }
            }
        }
    }

    private static func detail(for state: SampleBatcher) -> String? {
        if state.attitude.isBadFit { return "Head orientation does not agree with gravity. Reseat the headphones." }
        if state.aligner?.sharesPhoneClock == false, let offset = state.aligner?.offset {
            return "Timing aligned to within about \(Int((offset.uncertainty * 1000).rounded())) ms."
        }
        return nil
    }
}
#endif
