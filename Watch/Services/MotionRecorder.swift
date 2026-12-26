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
/// active workout and Series 8 / Ultra or later) and falls back to `CMMotionManager` at 100 Hz,
/// which is all an Apple Watch SE offers. Both keep running with the wrist down while a workout is active.
@MainActor
final class MotionRecorder {
    private nonisolated static let fallbackRate = 100.0
    private static let checkInterval: TimeInterval = 2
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
    /// System uptime, which stands still while the watch sleeps.
    private let lastDelivery = OSAllocatedUnfairLock(initialState: 0.0)
    private let grouper = OSAllocatedUnfairLock(initialState: SampleGrouper())
    /// No motion is arriving although it should. Updates have been restarted.
    var onStall: (() -> Void)?

    var isAvailable: Bool { CMBatchedSensorManager.isDeviceMotionSupported || motion.isDeviceMotionAvailable }
    /// Only the batched manager asks for motion access. `CMMotionManager` does not report a permission, so watches
    /// without batched motion are never turned away here; missing data shows up through `onStall`.
    static var isDenied: Bool {
        guard CMBatchedSensorManager.isDeviceMotionSupported else { return false }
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
        startWatchdog()
        return stream
    }

    /// Batched motion arrives about once per second; this waits for the delivery that covers the present moment,
    /// so stopping right afterwards loses nothing.
    func waitForPendingMotion() async {
        guard batched != nil else { return }
        let start = MonotonicClock.uptime.now()
        while MonotonicClock.uptime.now() - start < Self.longestDelivery, batched != nil, lastDelivery.withLock({ $0 }) <= start {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    func stop() {
        watchdog?.cancel()
        watchdog = nil
        stopBatched()
        stopFallback()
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

    /// The workout started after recording did, so high-rate motion is possible now. Does nothing on other watches.
    func switchToBatched() {
        guard let continuation, batched == nil, CMBatchedSensorManager.isDeviceMotionSupported else { return }
        stopFallback()
        startBatched(continuation)
    }

    private func startWatchdog() {
        watchdog = Task { [weak self] in
            var stall = StallDetector()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.checkInterval))
                guard !Task.isCancelled, let self, let continuation = self.continuation else { return }
                guard stall.check(silence: MonotonicClock.uptime.now() - self.lastDelivery.withLock { $0 }) else { continue }
                if self.batched != nil {
                    self.switchToFallback()
                } else {
                    Self.logger.error("No motion is arriving, restarting updates")
                    self.stopFallback()
                    self.startFallback(continuation)
                    self.onStall?()
                }
            }
        }
    }

    private func stopFallback() {
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
        let rest = grouper.withLock { $0.drain() }
        if !rest.isEmpty { continuation?.yield(Self.delivery(rest, rate: Self.fallbackRate)) }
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
        lastDelivery.withLock { $0 = MonotonicClock.uptime.now() }
        // Core Motion calls back on its own queue, so the closure must not inherit main-actor isolation.
        manager.startDeviceMotionUpdates { @Sendable [weak self] data, error in
            if let data, !data.isEmpty {
                lastDelivery.withLock { $0 = MonotonicClock.uptime.now() }
                continuation.yield(Self.delivery(data.map(Self.sample), rate: rate))
            } else if error != nil {
                Task { @MainActor in self?.switchToFallback() }
            }
        }
    }

    private func startFallback(_ continuation: AsyncStream<MotionDelivery>.Continuation) {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1 / Self.fallbackRate
        // Heading does not matter (headings are relative to address), so no magnetometer is used.
        let lastDelivery = lastDelivery, grouper = grouper
        lastDelivery.withLock { $0 = MonotonicClock.uptime.now() }
        _ = grouper.withLock { $0.drain() } // a late callback can leave samples from before a stop
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { @Sendable data, _ in
            guard let data else { return }
            let sample = Self.sample(data)
            guard let group = grouper.withLock({ $0.add(sample) }) else { return }
            lastDelivery.withLock { $0 = MonotonicClock.uptime.now() }
            continuation.yield(Self.delivery(group, rate: Self.fallbackRate))
        }
    }

    private nonisolated static func delivery(_ samples: [MotionSample], rate: Double) -> MotionDelivery {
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
