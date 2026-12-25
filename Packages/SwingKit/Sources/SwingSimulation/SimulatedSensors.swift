import Foundation
import SwingCore

public enum SimulatedSensors {
    /// Watch, headphones and phone sources that replay an endless synthetic range session in real time.
    public static func makeSources() -> [any MotionSource] {
        makeSources(seed: 2024, now: { ProcessInfo.processInfo.systemUptime })
    }

    /// `now` supplies the monotonic clock in seconds; a faster clock replays faster.
    public static func makeSources(seed: UInt64, now: @escaping @Sendable () -> TimeInterval) -> [any MotionSource] {
        let range = SimulatedRange(seed: seed)
        return [SensorSource.watch, .headphones, .phone].map { SimulatedMotionSource($0, range: range, now: now) }
    }
}

/// The scripted golfer shared by all simulated sensors, so their data describes the same movement.
final class SimulatedRange: @unchecked Sendable {
    private let lock = NSLock()
    private let seed: UInt64
    private var random: SeededGenerator
    private var rig = SensorRig()
    private var shape = SwingShape(club: .iron)
    private var script = MotionScript()
    private var sessionID: UUID?
    private var base: TimeInterval = 0
    private var active: Set<SensorSource> = [], paused: Set<SensorSource> = []
    private var frozenAt: TimeInterval?
    private var nextTakeaway = 0.0
    private var swingIndex = 0

    init(seed: UInt64) {
        self.seed = seed
        random = SeededGenerator(seed: seed)
    }

    /// Joins the running session or, for the first sensor, begins a new one.
    func join(_ source: SensorSource, config: WatchSessionConfig, now: TimeInterval) {
        lock.withLock {
            if active.isEmpty || sessionID != config.sessionID {
                sessionID = config.sessionID
                base = now
                random = SeededGenerator(seed: seed)
                rig = SensorRig(hand: config.handedness, watchWrist: config.watchWrist, watchCrown: config.watchCrown, seed: seed)
                shape = SwingShape(club: config.club)
                script = MotionScript()
                active = []; paused = []; frozenAt = nil
                swingIndex = 0
                nextTakeaway = 4
            }
            active.insert(source)
            paused.remove(source)
        }
    }

    func leave(_ source: SensorSource) { lock.withLock { _ = active.remove(source); paused.remove(source) } }

    func pause(_ source: SensorSource, now: TimeInterval) {
        lock.withLock {
            guard active.contains(source) else { return }
            paused.insert(source)
            if paused == active, frozenAt == nil { frozenAt = now }
        }
    }

    /// After a full pause the golfer is back at address and swings about 3 s later.
    func resume(_ source: SensorSource, now: TimeInterval) {
        lock.withLock {
            paused.remove(source)
            guard let pausedAt = frozenAt else { return }
            frozenAt = nil
            script.interrupt(at: pausedAt - base, until: now - base)
            nextTakeaway = now - base + 3
        }
    }

    /// Samples on the fixed grid of the session with `from < timestamp <= through`.
    func samples(_ source: SensorSource, after from: TimeInterval, through: TimeInterval) -> [MotionSample] {
        lock.withLock {
            let rate = rig.sampleRate(for: source)
            let first = max(0, Int(((from - base) * rate).rounded(.down)) + 1), last = Int(((through - base) * rate).rounded(.down))
            guard first <= last else { return [] }
            extend(to: Double(last) / rate + 1)
            // Sensors poll within a fraction of a second of each other.
            script.forget(before: Double(first) / rate - 30)
            return (first...last).map { i in
                var s = rig.sample(source, index: i, at: Double(i) / rate, state: script.state)
                s.timestamp += base
                return s
            }
        }
    }

    func sampleRate(_ source: SensorSource) -> Double { lock.withLock { rig.sampleRate(for: source) } }

    private func extend(to time: Double) {
        while script.end < time {
            let swing = shape.varied(using: &random)
            let gap = nextTakeaway - swing.addressHold - script.end
            if gap > 0 {
                if swingIndex == 0 || gap < 1.2 || script.placed.last.map({ if case .still = $0.element { true } else { false } }) == true {
                    script.append(.still(gap), seed: 0)
                } else {
                    let kind = [Distractor.walking, .waggle, .fidgeting, .waggle][swingIndex % 4]
                    script.append(.timedDistractor(kind, duration: gap), seed: random.next())
                }
            }
            script.append(.swing(swing), seed: 0)
            swingIndex += 1
            nextTakeaway += random.uniform(7...9)
        }
    }
}

final class SimulatedMotionSource: MotionSource, @unchecked Sendable {
    let source: SensorSource
    private let range: SimulatedRange
    private let now: @Sendable () -> TimeInterval
    private let statuses: Broadcaster<DeviceStatus>
    private let output = Broadcaster<MotionBatch>()
    private let lock = NSLock()

    private struct Run { var sessionID: UUID; var sequence = 0; var last: TimeInterval; var isPaused = false }
    private var run: Run?
    private var loop: Task<Void, Never>?

    /// Real time between batches.
    private static let batchInterval = Duration.milliseconds(100)
    /// After a longer stall (app suspended), data is skipped as a real sensor would, not backfilled.
    private static let maximumBacklog: TimeInterval = 5

    init(_ source: SensorSource, range: SimulatedRange, now: @escaping @Sendable () -> TimeInterval) {
        self.source = source; self.range = range; self.now = now
        statuses = Broadcaster(replaysLatest: true, initial: Self.status(source, .ready))
    }

    deinit { loop?.cancel() }

    private static func status(_ source: SensorSource, _ state: ConnectionState, rate: Double? = nil) -> DeviceStatus {
        DeviceStatus(source: source, state: state, name: "Simulated \(source.displayName)", sampleRate: rate,
                     detail: "Synthetic data for demonstration. No sensor is being read.", isSimulated: true)
    }

    func statusUpdates() -> AsyncStream<DeviceStatus> { statuses.stream() }
    func batches() -> AsyncStream<MotionBatch> { output.stream() }
    func prepare() async {}
    func clockOffset() async -> ClockOffset { .zero }

    func start(_ config: WatchSessionConfig) async throws {
        await stop()
        let time = now()
        range.join(source, config: config, now: time)
        lock.withLock {
            // Slightly early so the sample at the exact start time is included.
            run = Run(sessionID: config.sessionID, last: time - 1e-6)
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.batchInterval)
                    guard !Task.isCancelled, let self else { return }
                    self.emit()
                }
            }
        }
        statuses.send(Self.status(source, .streaming, rate: range.sampleRate(source)))
    }

    func pause() async {
        emit()
        guard lock.withLock({
            guard run?.isPaused == false else { return false }
            run?.isPaused = true
            return true
        }) else { return }
        range.pause(source, now: now())
        statuses.send(Self.status(source, .ready))
    }

    func resume() async {
        guard lock.withLock({ run?.isPaused == true }) else { return }
        let time = now()
        range.resume(source, now: time)
        lock.withLock { run?.isPaused = false; run?.last = time }
        statuses.send(Self.status(source, .streaming, rate: range.sampleRate(source)))
    }

    func stop() async {
        emit()
        let wasRunning = lock.withLock {
            loop?.cancel()
            loop = nil
            defer { run = nil }
            return run != nil
        }
        guard wasRunning else { return }
        range.leave(source)
        statuses.send(Self.status(source, .ready))
    }

    /// Sends every sample due by now. Timestamps come from the sample grid, so late wake-ups cause no drift.
    func emit() {
        lock.withLock {
            guard var current = run, !current.isPaused else { return }
            let time = now()
            if time - current.last > Self.maximumBacklog { current.last = time - 0.1 }
            let samples = range.samples(source, after: current.last, through: time)
            if !samples.isEmpty {
                // Sent inside the lock to keep batches in order.
                output.send(MotionBatch(sessionID: current.sessionID, source: source, sequence: current.sequence,
                                        samples: samples, isSimulated: true))
                current.sequence += 1
                current.last = samples.last!.timestamp + 1e-9
            }
            run = current
        }
    }
}
