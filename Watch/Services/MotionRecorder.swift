import CoreMotion
import Foundation
import os
import SwingCore

/// A delivery from Core Motion with both system clocks read at the moment it arrived.
struct MotionDelivery: Sendable {
    var samples: [MotionSample]
    var uptime: TimeInterval
    var continuous: TimeInterval
    /// Nominal rate of this stream in Hz.
    var inputRate: Double
}

/// Wrist device motion. Prefers `CMBatchedSensorManager` (200 Hz, delivered about once per second, needs an
/// active workout and Series 8 / Ultra or later) and falls back to `CMMotionManager` at 100 Hz.
@MainActor
final class MotionRecorder {
    private nonisolated static let fallbackRate = 100.0
    private static let longestDelivery: TimeInterval = 1.5
    private nonisolated static let logger = Logger(subsystem: "com.ferdinandpaloma.swingwright", category: "motion")

    private let motion = CMMotionManager()
    private var batched: CMBatchedSensorManager?
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var continuation: AsyncStream<MotionDelivery>.Continuation?
    private var watchdog: Task<Void, Never>?
    private let lastDelivery = OSAllocatedUnfairLock(initialState: Date.distantPast)

    var isAvailable: Bool { CMBatchedSensorManager.isDeviceMotionSupported || motion.isDeviceMotionAvailable }
    static var isDenied: Bool {
        let status = CMBatchedSensorManager.authorizationStatus
        return status == .denied || status == .restricted
    }

    /// The stream ends after `stop()`.
    func start(hasActiveWorkout: Bool) -> AsyncStream<MotionDelivery> {
        stop()
        let (stream, continuation) = AsyncStream<MotionDelivery>.makeStream()
        self.continuation = continuation
        if hasActiveWorkout, CMBatchedSensorManager.isDeviceMotionSupported {
            startBatched(continuation)
        } else {
            startFallback(continuation)
        }
        return stream
    }

    /// Batched motion arrives about once per second; this waits for the delivery that covers the present moment,
    /// so stopping right afterwards loses nothing.
    func waitForPendingMotion() async {
        guard batched != nil else { return }
        let start = Date()
        while Date().timeIntervalSince(start) < Self.longestDelivery, batched != nil, lastDelivery.withLock({ $0 }) <= start {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    func stop() {
        watchdog?.cancel()
        watchdog = nil
        stopBatched()
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
        continuation?.finish()
        continuation = nil
    }

    /// Continues the same stream without the batched manager, for example after the workout ended unexpectedly.
    func switchToFallback() {
        guard let continuation, batched != nil else { return }
        Self.logger.notice("Batched motion unavailable, using CMMotionManager")
        stopBatched()
        startFallback(continuation)
    }

    private func stopBatched() {
        batched?.stopDeviceMotionUpdates()
        batched = nil
    }

    private func startBatched(_ continuation: AsyncStream<MotionDelivery>.Continuation) {
        let manager = CMBatchedSensorManager()
        batched = manager
        let rate = manager.deviceMotionDataFrequency > 0 ? Double(manager.deviceMotionDataFrequency) : 200
        let lastDelivery = lastDelivery
        lastDelivery.withLock { $0 = Date() }
        // Core Motion calls back on its own queue, so the closure must not inherit main-actor isolation.
        manager.startDeviceMotionUpdates { @Sendable [weak self] data, error in
            if let data, !data.isEmpty {
                lastDelivery.withLock { $0 = Date() }
                continuation.yield(Self.delivery(data, rate: rate))
            } else if error != nil {
                Task { @MainActor in self?.switchToFallback() }
            }
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.batched != nil else { return }
                if Date().timeIntervalSince(lastDelivery.withLock { $0 }) > 4 { self.switchToFallback() }
            }
        }
    }

    private func startFallback(_ continuation: AsyncStream<MotionDelivery>.Continuation) {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1 / Self.fallbackRate
        // Heading does not matter (headings are relative to address), so no magnetometer is used.
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { @Sendable data, _ in
            guard let data else { return }
            continuation.yield(Self.delivery([data], rate: Self.fallbackRate))
        }
    }

    private nonisolated static func delivery(_ data: [CMDeviceMotion], rate: Double) -> MotionDelivery {
        let samples = data.map(sample)
        if let first = samples.first {
            let residual = MotionConversion.gravityResidual(attitude: first.attitude, gravity: first.gravity)
            if residual > 0.2 { logger.fault("Attitude does not match gravity, residual \(residual)") }
        }
        return MotionDelivery(samples: samples, uptime: MonotonicClock.uptime.now(),
                              continuous: MonotonicClock.continuous.now(), inputRate: rate)
    }

    private nonisolated static func sample(_ m: CMDeviceMotion) -> MotionSample {
        let q = m.attitude.quaternion
        return MotionSample(
            timestamp: m.timestamp,
            attitude: MotionConversion.attitude(x: q.x, y: q.y, z: q.z, w: q.w),
            rotationRate: Vector3(m.rotationRate.x, m.rotationRate.y, m.rotationRate.z),
            userAcceleration: Vector3(m.userAcceleration.x, m.userAcceleration.y, m.userAcceleration.z),
            gravity: Vector3(m.gravity.x, m.gravity.y, m.gravity.z))
    }
}
