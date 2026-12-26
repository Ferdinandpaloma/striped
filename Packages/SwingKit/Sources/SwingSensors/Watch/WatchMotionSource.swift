#if os(iOS)
import Foundation
import HealthKit
import SwingCore
@preconcurrency import WatchConnectivity

/// Apple Watch wrist motion over WatchConnectivity.
///
/// Link details beyond `WatchLink.swift`:
/// - Every batch sent with a reply handler is answered: `Data([1])` once accepted, empty data when refused.
///   Refused batches must be sent again with `transferFile`.
/// - The application context holds "phase" (`WatchStatus.Phase` raw value) and, during a session, "config"
///   (JSON `WatchSessionConfig`). "idle" means there is nothing to start; it is not a stop command.
public final class WatchMotionSource: NSObject, MotionSource, RemoteSessionProviding, WCSessionDelegate, @unchecked Sendable {
    public let source = SensorSource.watch

    private enum Limits {
        static let tick: TimeInterval = 0.25
        static let silence: TimeInterval = 3
        static let pingBurst = 8
        static let pingInterval: TimeInterval = 10
        static let adoption: TimeInterval = 10
        static let recordSave: TimeInterval = 15
        /// Lets stragglers of a finished session arrive together.
        static let drainDelay: TimeInterval = 3
        static let clockStep: TimeInterval = 0.1
        /// Longest wait for the watch to deliver its last batches when a session pauses or stops. Watches with
        /// batched motion only receive it about once per second.
        static let finalBatchWait: TimeInterval = 3
    }

    private struct Adoption {
        var config: WatchSessionConfig
        var since: TimeInterval
        var batches: [MotionBatch] = []
    }

    private let session: WCSession?
    private let store: WatchLinkStore
    private let queue = DispatchQueue(label: "swingwright.watch-link", qos: .userInitiated)
    private let ticker = Ticker()
    private let batchBroadcaster = Broadcaster<MotionBatch>()
    private let statusBroadcaster: Broadcaster<DeviceStatus>
    private let events = RemoteEventRelay()

    // Confined to `queue`.
    private var coordinator = WatchSessionCoordinator()
    private var clock = ClockSynchronizer()
    private var clockWallOffset = wallClockOffset()
    private var processor: WatchStreamProcessor?
    private var adoption: Adoption?
    private var records: [UUID: WatchLinkRecord] = [:]
    private var watchStatus: WatchStatus?
    private var pingID: UInt32 = 0
    private var burstRemaining = 0
    private var lastPing: TimeInterval = 0
    private var lastSave: TimeInterval = 0
    private var drainAt: TimeInterval?

    public override convenience init() { self.init(store: WatchLinkStore()) }

    init(store: WatchLinkStore) {
        self.store = store
        session = WCSession.isSupported() ? .default : nil
        statusBroadcaster = Broadcaster(replaysLatest: true, initial: DeviceStatus(
            source: .watch, state: session == nil ? .unsupported : .disconnected, name: "Apple Watch",
            detail: session == nil ? "This device cannot pair with an Apple Watch." : "Checking for your watch."))
        super.init()
        queue.async { [self] in records = store.loadRecords() }
        session?.delegate = self
        session?.activate()
    }

    // MARK: MotionSource

    public func statusUpdates() -> AsyncStream<DeviceStatus> { statusBroadcaster.stream() }
    public func batches() -> AsyncStream<MotionBatch> { batchBroadcaster.stream() }

    public func prepare() async {
        guard await activated(), let session, session.isPaired, session.isWatchAppInstalled else { return }
        await WorkoutAccess.request()
        queue.async { [self] in updateStatus() }
    }

    /// Succeeds while the watch is out of reach; it joins, or its recording is imported, later.
    public func start(_ config: WatchSessionConfig) async throws {
        guard await activated(), let session else { throw SwingError.sensorUnavailable(.watch) }
        guard session.isPaired else {
            throw SwingError.connectivity("No Apple Watch is paired with this iPhone.")
        }
        guard session.isWatchAppInstalled else {
            throw SwingError.connectivity("Swingwright is not installed on your Apple Watch. Install it from the Watch app.")
        }
        let watchStartedIt = queue.sync { begin(config) }
        guard !watchStartedIt, WorkoutAccess.isAuthorized else { return }
        // Failure is expected when the watch is off or out of range.
        Task { try? await WorkoutAccess.store.startWatchApp(toHandle: WorkoutAccess.golfConfiguration) }
    }

    public func pause() async {
        let mayHaveMore = queue.sync {
            let wasRecording = isWatchRecording
            deliver(coordinator.setPhase(.paused, now: uptime()))
            publishContext()
            updateStatus()
            return wasRecording
        }
        if mayHaveMore { await waitForWatch { self.watchHasDelivered(as: .paused) } }
        queue.sync {
            // Nothing more is coming, so stop waiting for gaps to fill.
            guard processor != nil else { return }
            let output = processor!.flush(now: uptime())
            emit(output, config: processor!.link.config)
        }
    }

    public func resume() async {
        queue.sync {
            deliver(coordinator.setPhase(.recording, now: uptime()))
            publishContext()
            updateStatus()
        }
    }

    public func stop() async {
        let mayHaveMore = queue.sync {
            let wasRecording = isWatchRecording
            deliver(coordinator.stop(now: uptime()))
            publishContext()
            return wasRecording
        }
        if mayHaveMore { await waitForWatch { self.watchHasDelivered(as: .idle) } }
        queue.sync { finish() }
    }

    /// `condition` runs on `queue`.
    private func waitForWatch(until condition: @escaping () -> Bool) async {
        let deadline = uptime() + Limits.finalBatchWait
        while uptime() < deadline, !queue.sync(execute: condition) {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { break }
        }
    }

    public func clockOffset() async -> ClockOffset {
        queue.sync { processor?.clockOffset ?? clock.offset(at: uptime() - (clock.points.last?.offset ?? 0)) ?? .zero }
    }

    // MARK: RemoteSessionProviding

    public func remoteEvents() -> AsyncStream<RemoteSessionEvent> {
        let stream = events.stream()
        queue.async { [self] in drainInbox() }
        return stream
    }

    public func changeClub(_ club: Club) async {
        queue.sync {
            deliver(coordinator.changeClub(club, now: uptime()))
            publishContext()
        }
    }

    public func send(_ summary: SwingSummary) async { queue.sync { deliver([.swing(summary)]) } }

    // MARK: Session (on `queue`)

    /// Returns true when the watch is already recording this session.
    private func begin(_ config: WatchSessionConfig) -> Bool {
        let now = uptime()
        checkClock()
        processor = WatchStreamProcessor(link: WatchLinkRecord(config: config, clock: clock, phoneWallOffset: wallClockOffset()))
        lastSave = now
        watchStatus = nil
        if let held = adoption {
            adoption = nil
            if held.config.sessionID == config.sessionID {
                for batch in held.batches { receive(batch, now: now) }
            } else { keep(held) }
        }
        deliver(coordinator.start(config, now: now))
        publishContext()
        burstRemaining = Limits.pingBurst
        startTicking()
        updateStatus()
        return coordinator.isConfirmed
    }

    private var isWatchRecording: Bool {
        coordinator.isConfirmed && coordinator.watch?.phase == .recording && session?.isReachable == true
    }

    private func watchHasDelivered(as phase: WatchStatus.Phase) -> Bool {
        coordinator.watch?.phase == phase && watchStatus?.phase == phase && watchStatus?.pendingBatches == 0
    }

    private func finish() {
        guard var ending = processor else { return }
        let now = uptime()
        emit(ending.flush(now: now), config: ending.link.config)
        let record = ending.link
        records[record.config.sessionID] = record
        store.save(records)
        processor = nil
        // Keep ticking briefly to repeat an unconfirmed stop and collect stragglers.
        drainAt = now + Limits.drainDelay
        updateStatus()
    }

    private func startTicking() {
        ticker.start(every: Limits.tick, on: queue) { [weak self] in self?.tick() }
    }

    private func tick() {
        let now = uptime()
        checkClock()
        if processor != nil {
            let output = processor!.tick(now: now)
            emit(output, config: processor!.link.config)
            if now - lastSave > Limits.recordSave, let link = processor?.link {
                lastSave = now
                records[link.config.sessionID] = link
                store.save(records)
            }
        }
        if let held = adoption, now - held.since > Limits.adoption {
            adoption = nil
            keep(held)
        }
        if session?.isReachable == true {
            deliver(coordinator.reconcile(now: now))
            if processor != nil || adoption != nil { pingIfDue(now) }
        }
        if let due = drainAt, now >= due {
            drainAt = nil
            drainInbox()
        }
        updateStatus()
        if processor == nil, adoption == nil, drainAt == nil, now - lastSave > 60 { ticker.stop() }
    }

    /// Sleep or a clock change moves the two clocks apart; earlier exchanges no longer apply.
    private func checkClock() {
        let current = wallClockOffset()
        guard abs(current - clockWallOffset) > Limits.clockStep else { return }
        clockWallOffset = current
        clock.reset()
        burstRemaining = Limits.pingBurst
    }

    private func pingIfDue(_ now: TimeInterval) {
        guard burstRemaining > 0 || now - lastPing >= Limits.pingInterval else { return }
        burstRemaining = max(0, burstRemaining - 1)
        lastPing = now
        pingID &+= 1
        deliver([.clockPing(id: pingID, phoneTime: uptime())])
    }

    // MARK: Receiving (on `queue`)

    /// True once the batch is safely in the pipeline or on disk.
    @discardableResult
    private func receive(_ batch: MotionBatch, now: TimeInterval) -> Bool {
        let id = batch.sessionID
        if processor?.link.config.sessionID == id {
            coordinator.receivedBatch(sessionID: id)
            let output = processor!.receive(batch, now: now)
            emit(output, config: processor!.link.config)
            return true
        }
        if adoption?.config.sessionID == id {
            adoption?.batches.append(batch)
            return true
        }
        if let record = records[id] {
            // A straggler from a session that already stopped.
            guard !record.discardsLateData else { return true }
            guard (try? store.enqueue([batch], config: record.config)) != nil else { return false }
            drainAt = now + Limits.drainDelay
            startTicking()
            return true
        }
        return false
    }

    private func receive(_ message: LinkMessage, at arrival: TimeInterval) {
        if case .clockPong(_, let phoneTime, let watchTime) = message {
            guard clock.addRoundTrip(sent: phoneTime, received: arrival, deviceTime: watchTime), processor != nil else { return }
            let output = processor!.updateClock(clock, now: arrival)
            emit(output, config: processor!.link.config)
            return
        }
        if case .status(let status) = message { watchStatus = status }
        guard let event = coordinator.receive(message) else { return updateStatus() }
        switch event {
        case .start(let config):
            if let held = adoption { keep(held) }
            adoption = Adoption(config: config, since: arrival)
            burstRemaining = Limits.pingBurst
            lastSave = arrival
            startTicking()
            events.send(.start(config))
        case .pause(let id): events.send(.pause(id))
        case .resume(let id): events.send(.resume(id))
        case .stop(let id): events.send(.stop(id))
        }
        updateStatus()
    }

    private func emit(_ output: WatchStreamProcessor.Output, config: WatchSessionConfig) {
        for batch in output.live { batchBroadcaster.send(batch) }
        if !output.late.isEmpty { events.send(.imported(config, output.late)) }
    }

    /// Saves batches the controller never picked up, to be imported as a session of their own.
    private func keep(_ held: Adoption) {
        guard !held.batches.isEmpty else { return }
        if records[held.config.sessionID] == nil {
            records[held.config.sessionID] = WatchLinkRecord(config: held.config, clock: clock, phoneWallOffset: wallClockOffset())
        }
        try? store.enqueue(held.batches, config: held.config)
        drainAt = uptime() + Limits.drainDelay
    }

    private func drainInbox() {
        guard events.hasSubscribers else { return }
        let deliveries = store.deliveries()
        guard !deliveries.isEmpty else { return }
        for delivery in deliveries {
            let id = delivery.config.sessionID
            let mapped: [MotionBatch]
            if processor?.link.config.sessionID == id {
                mapped = processor!.importing(delivery.batches)
            } else {
                var record = records[id] ?? WatchLinkRecord(config: delivery.config, clock: clock, phoneWallOffset: wallClockOffset())
                mapped = record.discardsLateData ? [] : record.importing(delivery.batches)
                records[id] = record
            }
            if !mapped.isEmpty { events.send(.imported(delivery.config, mapped)) }
            store.remove(delivery.files)
        }
        store.save(records)
    }

    // MARK: Sending (on `queue`)

    /// Undelivered commands are repeated by `reconcile`; pings and summaries are only useful now.
    private func deliver(_ messages: [LinkMessage]) {
        guard let session, session.activationState == .activated, session.isReachable else { return }
        for message in messages {
            guard let data = try? LinkEnvelope.message(message).encode() else { continue }
            session.sendMessageData(data, replyHandler: nil, errorHandler: { _ in })
        }
    }

    private func publishContext() {
        guard let session, session.activationState == .activated else { return }
        var context: [String: Any] = ["phase": (coordinator.desired?.phase ?? .idle).rawValue]
        if let config = coordinator.desired?.config, let data = try? JSONEncoder().encode(config) { context["config"] = data }
        try? session.updateApplicationContext(context)
    }

    private func activated() async -> Bool {
        guard let session else { return false }
        for _ in 0..<40 where session.activationState != .activated { try? await Task.sleep(for: .milliseconds(50)) }
        return session.activationState == .activated
    }

    private func updateStatus() {
        guard let session else { return }
        let now = uptime()
        let conditions = WatchLinkConditions(
            isActivated: session.activationState == .activated, isPaired: session.isPaired,
            isInstalled: session.isWatchAppInstalled, isReachable: session.isReachable,
            canWake: WorkoutAccess.isAuthorized, phase: processor == nil ? nil : coordinator.desired?.phase,
            hasJoined: coordinator.isConfirmed,
            isReceiving: processor?.lastArrival.map { now - $0 < Limits.silence } ?? false)
        var status = DeviceStatus(source: .watch, state: conditions.state, name: "Apple Watch",
                                  batteryLevel: watchStatus?.batteryLevel, detail: conditions.detail)
        if status.state == .streaming { status.sampleRate = processor?.observedRate?.rounded() }
        if status != statusBroadcaster.current { statusBroadcaster.send(status) }
    }

    // MARK: WCSessionDelegate

    public func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        queue.async { [self] in
            // A context left over from a session the app did not finish must not restart the watch.
            publishContext()
            updateStatus()
        }
    }

    public func sessionDidBecomeInactive(_ session: WCSession) { queue.async { [self] in updateStatus() } }

    /// The golfer switched to another watch.
    public func sessionDidDeactivate(_ session: WCSession) {
        queue.async { [self] in clock.reset(); updateStatus() }
        session.activate()
    }

    public func sessionWatchStateDidChange(_ session: WCSession) { queue.async { [self] in updateStatus() } }

    public func sessionReachabilityDidChange(_ session: WCSession) {
        queue.async { [self] in
            if session.isReachable {
                deliver(coordinator.reconcile(now: uptime(), force: true))
                burstRemaining = Limits.pingBurst
            }
            updateStatus()
        }
    }

    public func session(_ session: WCSession, didReceiveMessageData messageData: Data) { _ = accept(messageData) }

    public func session(_ session: WCSession, didReceiveMessageData messageData: Data, replyHandler: @escaping (Data) -> Void) {
        replyHandler(accept(messageData) ? Data([1]) : Data())
    }

    private func accept(_ data: Data) -> Bool {
        let arrival = uptime()
        switch try? LinkEnvelope.decode(data) {
        case .message(let message):
            queue.sync { receive(message, at: arrival) }
            return true
        case .batch(let batch):
            return queue.sync { receive(batch, now: arrival) }
        case nil:
            return false
        }
    }

    public func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let data = file.metadata?["config"] as? Data,
              let config = try? JSONDecoder().decode(WatchSessionConfig.self, from: data) else { return }
        // The system deletes the file when this method returns.
        try? store.receive(file: file.fileURL, config: config)
        queue.async { [self] in drainInbox() }
    }
}
#endif
