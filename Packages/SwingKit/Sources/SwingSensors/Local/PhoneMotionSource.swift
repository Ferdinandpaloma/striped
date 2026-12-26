#if os(iOS)
import CoreMotion
import Foundation
import SwingCore
import UIKit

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
    /// Time for the sensor to deliver again before it is restarted once more.
    private static let restartGrace: TimeInterval = 3
    // Confined to `controlQueue`.
    private var lastRestart: TimeInterval = 0
    private var restarts = 0
    private var lastError: String?

    public init() {
        motionQueue = OperationQueue()
        motionQueue.name = "swingwright.phone-motion.samples"
        motionQueue.maxConcurrentOperationCount = 1
        motionQueue.qualityOfService = .userInitiated
        stream = LocalMotionStream(status: DeviceStatus(
            source: .phone, state: manager.isDeviceMotionAvailable ? .ready : .unsupported, name: "iPhone",
            detail: manager.isDeviceMotionAvailable ? nil : "This device has no motion sensors."))
        keeper.endLeftover()
        // A session started from the watch while the iPhone is locked may not be allowed to begin a workout, and
        // access can be granted later. Opening the app is the next chance.
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            controlQueue.async { if self.stream.isCollecting { self.keeper.start() } }
        }
    }

    public func statusUpdates() -> AsyncStream<DeviceStatus> { stream.status.stream() }
    public func batches() -> AsyncStream<MotionBatch> { stream.batches.stream() }
    /// Device motion has never needed a prompt; background running on iOS 26 and later does.
    public func prepare() async {
        guard manager.isDeviceMotionAvailable, PhoneWorkoutKeeper.isSupported else { return }
        await WorkoutAccess.request()
    }

    /// iOS 27.2 added a status for motion sensors without documenting a prompt, so only a clear refusal counts.
    private static var isDenied: Bool {
        guard #available(iOS 27.2, *) else { return false }
        return [.denied, .restricted].contains(CMMotionManager.authorizationStatus)
    }
    private static let deniedText = "Turn on Motion & Fitness for Swingwright in Settings > Privacy & Security."

    public func diagnostics() async -> [DiagnosticItem] {
        controlQueue.sync {
            var items = stream.diagnosticItems
            if #available(iOS 27.2, *) { items.append(.init("Motion access", CMMotionManager.authorizationStatus.label)) }
            items.append(.init("Background workout", keeper.isRunning ? "Running"
                : !PhoneWorkoutKeeper.isSupported ? "Needs iOS 26" : WorkoutAccess.isAuthorized ? "Not running" : "No workout access"))
            items.append(.init("Sensor restarts", "\(restarts)"))
            items.append(.init("Last error", lastError ?? keeper.lastError ?? "None"))
            return items
        }
    }
    public func clockOffset() async -> ClockOffset { .zero }

    public func start(_ config: WatchSessionConfig) async throws {
        guard manager.isDeviceMotionAvailable else { throw SwingError.sensorUnavailable(.phone) }
        if Self.isDenied {
            stream.updateStatus { $0.state = .permissionDenied; $0.detail = Self.deniedText }
            throw SwingError.permissionDenied(Self.deniedText)
        }
        controlQueue.sync {
            restarts = 0
            lastRestart = 0
            lastError = nil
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
            ? WorkoutAccess.isAuthorized
                ? "Recording may stop when the iPhone locks. Keep the screen on, or reopen Swingwright to try again."
                : "To keep recording while the iPhone is locked, allow workouts in Settings > Privacy & Security > Health > Swingwright. Until then, keep the screen on."
            : "Keep the screen on. On this iOS version recording continues with the iPhone locked only while the metronome or feedback is playing."
    }

    private func startUpdates() {
        manager.deviceMotionUpdateInterval = 0.01
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { [weak self] motion, error in
            guard let self else { return }
            guard let motion else {
                guard let error else { return }
                let isRefused = (error as NSError).domain == CMErrorDomain && (error as NSError).code == Int(CMErrorNotAuthorized.rawValue)
                controlQueue.async { [self] in lastError = error.localizedDescription }
                if isRefused { stream.updateStatus { $0.state = .permissionDenied; $0.sampleRate = nil; $0.detail = Self.deniedText } }
                return
            }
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
        let now = uptime()
        guard stream.isCollecting, stream.silence(now: now) > Self.stallLimit, now - lastRestart > Self.restartGrace,
              stream.currentStatus.state != .permissionDenied else { return }
        lastRestart = now
        restarts += 1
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
