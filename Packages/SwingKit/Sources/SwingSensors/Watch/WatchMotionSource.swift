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
        /// Opening the watch app fails while the watch is locked, busy or out of range, so try a few times.
        static let wakeInterval: TimeInterval = 20
        static let wakeAttempts = 4
        /// Data for a finished session is imported at least this often while more keeps arriving.
        static let longestDrainWait: TimeInterval = 30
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
    private var drainWanted: TimeInterval?
    /// Files handed to the app that it has not confirmed as stored.
    private var importing: Set<URL> = []
    /// From any status since launch. The inner nil means the watch app is too old to say.
    private var watchVersion: String??
    private var lastOffset: ClockOffset?
    private var wakes = (count: 0, last: 0.0)
    private var isSwitchingWatch = false
    private var roundTrips = (sent: 0, answered: 0, latest: nil as TimeInterval?)
    private var refusedBatches = 0
    private var lastMessage: TimeInterval?
    private var lastError: String?

    private static let phoneVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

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
        queue.sync {
            wakes = (0, 0)
            if !begin(config) { wakeWatch() }
        }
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

    public func diagnostics() async -> [DiagnosticItem] {
        queue.sync {
            guard let session else { return [.init("Supported", "No")] }
            let now = uptime()
            var items: [DiagnosticItem] = [
                .init("Connection", session.activationState == .activated ? "Active" : "Not active"),
                .yesNo("Paired", session.isPaired),
                .yesNo("App installed on watch", session.isWatchAppInstalled),
                .yesNo("Reachable", session.isReachable),
                .yesNo("Can open the watch app", WorkoutAccess.isAuthorized),
                .init("Watch app version", watchVersion.map { $0 ?? "Older than this app" } ?? "Not reported yet"),
                .init("Watch phase", (watchStatus?.phase ?? coordinator.watch?.phase)?.rawValue.capitalized ?? "Unknown"),
                .yesNo("Joined this session", coordinator.isConfirmed),
            ]
            if let status = watchStatus {
                items.append(.init("Batches waiting on watch", "\(status.pendingBatches)"))
                if status.sampleRate > 0 { items.append(.init("Rate on watch", String(format: "%.0f Hz", status.sampleRate))) }
            }
            items.append(.init("Clock exchanges", "\(roundTrips.answered) of \(roundTrips.sent)"))
            if let latest = roundTrips.latest { items.append(.milliseconds("Latest round trip", latest)) }
            if let offset = processor?.clockOffset ?? lastOffset {
                items.append(.init("Clock offset", String(format: "%.3f s", offset.offset)))
                items.append(.milliseconds("Clock uncertainty", offset.uncertainty))
            }
            items.append(.ago("Last motion", processor?.lastArrival, now: now))
            items.append(.ago("Last message", lastMessage, now: now))
            if refusedBatches > 0 { items.append(.init("Batches sent back", "\(refusedBatches)")) }
            let waiting = store.waitingFiles
            if waiting > 0 { items.append(.init("Recordings to import", "\(waiting)")) }
            items.append(.init("Last error", lastError ?? "None"))
            return items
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
        queue.sync { processor?.clockOffset ?? lastOffset ?? ClockOffset(offset: 0, uncertainty: 1) }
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
        // The watch may have slept since the last session, which moves its clock. Exchanges made while waiting for
        // this session to be adopted are fresh.
        if adoption?.config.sessionID != config.sessionID { clock.reset() }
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
        lastOffset = ending.clockOffset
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
        } else if processor != nil, !coordinator.isConfirmed, coordinator.desired?.phase == .recording,
                  wakes.count < Limits.wakeAttempts, now - wakes.last > Limits.wakeInterval {
            wakeWatch()
        }
        if let due = drainAt, now >= due || now - (drainWanted ?? now) > Limits.longestDrainWait {
            drainAt = nil
            drainWanted = nil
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
        processor?.clockStepped(phoneWallOffset: current)
    }

    private func scheduleDrain(_ now: TimeInterval) {
        drainAt = now + Limits.drainDelay
        drainWanted = drainWanted ?? now
        if !ticker.isRunning { startTicking() }
    }

    /// Opens the watch app through HealthKit. Does nothing without workout access.
    private func wakeWatch() {
        guard WorkoutAccess.isAuthorized else { return }
        wakes = (wakes.count + 1, uptime())
        Task {
            do { try await WorkoutAccess.store.startWatchApp(toHandle: WorkoutAccess.golfConfiguration) } catch {
                note("Opening the watch app", error)
            }
        }
    }

    /// From any thread.
    private func note(_ action: String, _ error: any Error) {
        let text = "\(action): \(error.localizedDescription)"
        queue.async { [self] in lastError = text }
    }

    private func pingIfDue(_ now: TimeInterval) {
        guard burstRemaining > 0 || now - lastPing >= Limits.pingInterval else { return }
        burstRemaining = max(0, burstRemaining - 1)
        lastPing = now
        pingID &+= 1
        roundTrips.sent += 1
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
            do { try store.enqueue([batch], config: record.config) } catch {
                note("Saving watch data", error)
                return false
            }
            scheduleDrain(now)
            return true
        }
        refusedBatches += 1
        return false
    }

    private func receive(_ message: LinkMessage, at arrival: TimeInterval) {
        if case .clockPong(_, let phoneTime, let watchTime) = message {
            guard clock.addRoundTrip(sent: phoneTime, received: arrival, deviceTime: watchTime) else { return }
            roundTrips.answered += 1
            roundTrips.latest = arrival - phoneTime
            guard processor != nil else { return }
            let output = processor!.updateClock(clock, now: arrival)
            emit(output, config: processor!.link.config)
            return
        }
        if case .missedSwing(let id, let watchTime) = message {
            guard let processor, processor.link.config.sessionID == id else { return }
            // Without a clock match, the arrival time is the better guess.
            let offset = processor.clockOffset
            events.send(.missedSwing(id, at: offset.uncertainty < 1 ? watchTime + offset.offset : arrival))
            return
        }
        if case .status(let status) = message {
            watchStatus = status
            watchVersion = .some(status.appVersion)
        }
        guard let event = coordinator.receive(message) else {
            if coordinator.hasPendingCommand, !ticker.isRunning { lastSave = arrival; startTicking() }
            return updateStatus()
        }
        switch event {
        case .start(let config):
            // The watch repeated itself; the controller already has this one.
            if adoption?.config.sessionID == config.sessionID { return updateStatus() }
            if let held = adoption { keep(held) }
            clock.reset()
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
        if !output.late.isEmpty { events.send(.imported(config, output.late, stored: { _ in })) }
    }

    /// Saves batches the controller never picked up, to be imported as a session of their own.
    private func keep(_ held: Adoption) {
        guard !held.batches.isEmpty else { return }
        if records[held.config.sessionID] == nil {
            records[held.config.sessionID] = WatchLinkRecord(config: held.config, clock: clock, phoneWallOffset: wallClockOffset())
        }
        do { try store.enqueue(held.batches, config: held.config) } catch { note("Saving watch data", error) }
        scheduleDrain(uptime())
    }

    private func drainInbox() {
        guard events.hasSubscribers else { return }
        for delivery in store.deliveries(excluding: importing) {
            // Worked out on a copy: the data counts as received only once it is stored.
            var record = linkRecord(delivery.config)
            let mapped = record.discardsLateData ? [] : record.importing(delivery.batches)
            guard !mapped.isEmpty else { finishImport(delivery, isStored: true); continue }
            importing.formUnion(delivery.files.map(\.standardizedFileURL))
            events.send(.imported(delivery.config, mapped, stored: { [weak self] isStored in
                guard let self else { return }
                queue.async { self.finishImport(delivery, isStored: isStored) }
            }))
        }
    }

    private func linkRecord(_ config: WatchSessionConfig) -> WatchLinkRecord {
        if let link = processor?.link, link.config.sessionID == config.sessionID { return link }
        return records[config.sessionID] ?? WatchLinkRecord(config: config, clock: clock, phoneWallOffset: wallClockOffset())
    }

    /// Files that could not be stored stay for the next drain or launch.
    private func finishImport(_ delivery: WatchLinkStore.Delivery, isStored: Bool) {
        importing.subtract(delivery.files.map(\.standardizedFileURL))
        guard isStored else { return }
        if processor?.link.config.sessionID == delivery.config.sessionID {
            _ = processor!.importing(delivery.batches)
        } else {
            var record = linkRecord(delivery.config)
            if !record.discardsLateData { _ = record.importing(delivery.batches) }
            records[delivery.config.sessionID] = record
        }
        store.save(records)
        store.remove(delivery.files)
    }

    // MARK: Sending (on `queue`)

    /// Undelivered commands are repeated by `reconcile`; pings and summaries are only useful now.
    private func deliver(_ messages: [LinkMessage]) {
        guard let session, session.activationState == .activated, session.isReachable else { return }
        for message in messages {
            guard let data = try? LinkEnvelope.message(message).encode() else { continue }
            session.sendMessageData(data, replyHandler: nil, errorHandler: { [weak self] in self?.note("Sending to the watch", $0) })
        }
    }

    private func publishContext() {
        guard let session, session.activationState == .activated else { return }
        var context: [String: Any] = ["phase": (coordinator.desired?.phase ?? .idle).rawValue]
        if let config = coordinator.desired?.config, let data = try? JSONEncoder().encode(config) { context["config"] = data }
        do { try session.updateApplicationContext(context) } catch { note("Sharing settings with the watch", error) }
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
            isReceiving: processor?.lastArrival.map { now - $0 < Limits.silence } ?? false,
            watchApp: watchVersion.map { .init(watch: $0, phone: Self.phoneVersion) },
            isRecordingAlone: adoption == nil && coordinator.isWatchRecordingAlone)
        var status = DeviceStatus(source: .watch, state: conditions.state, name: "Apple Watch",
                                  batteryLevel: watchStatus?.batteryLevel, detail: conditions.detail)
        if status.state == .streaming { status.sampleRate = processor?.observedRate?.rounded() }
        if status != statusBroadcaster.current { statusBroadcaster.send(status) }
    }

    // MARK: WCSessionDelegate

    public func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        if let error { note("Connecting to the watch", error) }
        queue.async { [self] in
            if isSwitchingWatch, activationState == .activated {
                isSwitchingWatch = false
                wakes = (0, 0)
                if session.isReachable { deliver(coordinator.reconcile(now: uptime(), force: true)) }
            }
            // A context left over from a session the app did not finish must not restart the watch.
            publishContext()
            updateStatus()
        }
    }

    public func sessionDidBecomeInactive(_ session: WCSession) { queue.async { [self] in updateStatus() } }

    /// The golfer switched to another watch.
    public func sessionDidDeactivate(_ session: WCSession) {
        queue.async { [self] in
            isSwitchingWatch = true
            clock.reset()
            watchStatus = nil
            watchVersion = nil
            coordinator.watchChanged()
            if let config = processor?.link.config {
                let output = processor!.watchChanged(phoneWallOffset: wallClockOffset(), now: uptime())
                emit(output, config: config)
            }
            updateStatus()
        }
        session.activate()
    }

    public func sessionWatchStateDidChange(_ session: WCSession) { queue.async { [self] in updateStatus() } }

    public func sessionReachabilityDidChange(_ session: WCSession) {
        queue.async { [self] in
            if session.isReachable {
                deliver(coordinator.reconcile(now: uptime(), force: true))
                burstRemaining = Limits.pingBurst
                // A stop that could not be sent before is repeated until the watch confirms it.
                if coordinator.hasPendingCommand, !ticker.isRunning { lastSave = uptime(); startTicking() }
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
            queue.sync {
                lastMessage = arrival
                checkClock()
                receive(message, at: arrival)
            }
            return true
        case .batch(let batch):
            return queue.sync {
                lastMessage = arrival
                checkClock()
                return receive(batch, now: arrival)
            }
        case nil:
            queue.async { [self] in lastError = "The watch sent something this version cannot read." }
            return false
        }
    }

    public func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let data = file.metadata?["config"] as? Data,
              let config = try? JSONDecoder().decode(WatchSessionConfig.self, from: data) else {
            queue.async { [self] in lastError = "A recording from the watch had no session details." }
            return
        }
        // The system deletes the file when this method returns.
        do { try store.receive(file: file.fileURL, config: config) } catch { note("Saving a watch recording", error) }
        queue.async { [self] in drainInbox() }
    }
}
#endif
