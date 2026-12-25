#if os(iOS)
import CoreMotion
import Foundation
import SwingCore

/// iPhone device motion at 100 Hz, for hip rotation from a pocket or waistband.
public final class PhoneMotionSource: MotionSource, @unchecked Sendable {
    public let source = SensorSource.phone
    private static let stallLimit: TimeInterval = 2
    /// A hole this long means iOS suspended the app rather than a scheduling hiccup.
    private static let suspensionGap: TimeInterval = 1.5

    private let manager = CMMotionManager()
    private let motionQueue: OperationQueue
    private let controlQueue = DispatchQueue(label: "swingwright.phone-motion")
    private let stream: LocalMotionStream
    private let keeper = PhoneWorkoutKeeper()
    private let ticker = Ticker()

    public init() {
        motionQueue = OperationQueue()
        motionQueue.name = "swingwright.phone-motion.samples"
        motionQueue.maxConcurrentOperationCount = 1
        motionQueue.qualityOfService = .userInitiated
        stream = LocalMotionStream(status: DeviceStatus(
            source: .phone, state: manager.isDeviceMotionAvailable ? .ready : .unsupported, name: "iPhone",
            detail: manager.isDeviceMotionAvailable ? nil : "This device has no motion sensors."))
    }

    public func statusUpdates() -> AsyncStream<DeviceStatus> { stream.status.stream() }
    public func batches() -> AsyncStream<MotionBatch> { stream.batches.stream() }
    /// Core Motion device motion needs no prompt; background running on iOS 26 and later does.
    public func prepare() async {
        guard manager.isDeviceMotionAvailable, PhoneWorkoutKeeper.isSupported else { return }
        await WorkoutAccess.request()
    }
    public func clockOffset() async -> ClockOffset { .zero }

    public func start(_ config: WatchSessionConfig) async throws {
        guard manager.isDeviceMotionAvailable else { throw SwingError.sensorUnavailable(.phone) }
        controlQueue.sync {
            stream.begin(sessionID: config.sessionID)
            keeper.start()
            startUpdates()
            ticker.start(every: 1, on: controlQueue) { [weak self] in self?.checkForStall() }
            stream.updateStatus { $0.state = .streaming; $0.sampleRate = nil; $0.detail = self.backgroundNote }
        }
    }

    public func pause() async {
        controlQueue.sync {
            guard stream.isCollecting else { return }
            manager.stopDeviceMotionUpdates()
            stream.pause()
            keeper.pause()
            stream.updateStatus { $0.state = .ready; $0.sampleRate = nil }
        }
    }

    public func resume() async {
        controlQueue.sync {
            guard stream.isActive, !stream.isCollecting else { return }
            stream.resume()
            keeper.resume()
            startUpdates()
            stream.updateStatus { $0.state = .streaming }
        }
    }

    public func stop() async {
        controlQueue.sync {
            guard stream.isActive else { return }
            ticker.stop()
            manager.stopDeviceMotionUpdates()
            stream.end()
            keeper.stop()
            stream.updateStatus { $0.state = .ready; $0.sampleRate = nil; $0.detail = nil }
        }
    }

    private var backgroundNote: String? {
        if keeper.isRunning { return nil }
        return PhoneWorkoutKeeper.isSupported
            ? "Allow workout access in Settings > Health to keep recording while the iPhone is locked. Until then, keep the screen on."
            : "Keep the screen on. On this iOS version recording continues with the iPhone locked only while the metronome or feedback is playing."
    }

    private func startUpdates() {
        manager.deviceMotionUpdateInterval = 0.01
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            guard let (_, state) = stream.append(MotionSample(motion), arrival: uptime()) else { return }
            stream.updateStatus {
                guard $0.state == .streaming || $0.state == .reconnecting else { return }
                $0.state = .streaming
                $0.sampleRate = state.observedRate?.rounded()
                if state.attitude.isBadFit {
                    $0.detail = "Orientation does not agree with gravity. Restart the session if this continues."
                } else if state.largestGap > Self.suspensionGap {
                    $0.detail = "Recording was interrupted for \(Int(state.largestGap.rounded())) s. "
                        + (self.backgroundNote ?? "iOS paused the app.")
                } else {
                    $0.detail = self.backgroundNote
                }
            }
        }
    }

    private func checkForStall() {
        guard stream.isCollecting, stream.silence(now: uptime()) > Self.stallLimit else { return }
        stream.updateStatus { $0.state = .reconnecting; $0.sampleRate = nil; $0.detail = "Motion data stopped. Restarting the sensor." }
        manager.stopDeviceMotionUpdates()
        startUpdates()
    }
}

extension MotionSample {
    /// The attitude is passed through unchanged; `AttitudeResolver` confirms its direction against gravity.
    init(_ m: CMDeviceMotion) {
        let q = m.attitude.quaternion
        self.init(timestamp: m.timestamp,
                  attitude: Quaternion(w: q.w, x: q.x, y: q.y, z: q.z),
                  rotationRate: Vector3(m.rotationRate.x, m.rotationRate.y, m.rotationRate.z),
                  userAcceleration: Vector3(m.userAcceleration.x, m.userAcceleration.y, m.userAcceleration.z),
                  gravity: Vector3(m.gravity.x, m.gravity.y, m.gravity.z))
    }
}
#endif
