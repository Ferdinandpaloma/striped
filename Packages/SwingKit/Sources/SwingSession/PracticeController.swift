import Foundation
import Observation
import OSLog
import SwingCore

/// Owns the practice lifecycle and is the single object the UI observes for devices and live data.
@MainActor @Observable
public final class PracticeController {
    public enum State: Sendable, Equatable { case idle, starting, recording, paused, stopping, calibrating(SensorSource) }

    public private(set) var state: State = .idle
    /// Current or most recently finished session.
    public private(set) var session: SessionRecord?
    public private(set) var devices: [SensorSource: DeviceStatus] = [:]
    public private(set) var calibrations: [SensorSource: SensorCalibration] = [:]
    public private(set) var currentPhase: SwingPhase?
    /// rad/s magnitude of the newest sample per source.
    public private(set) var liveRotation: [SensorSource: Double] = [:]
    /// Reception figures for the current or latest session.
    public var diagnostics: [SensorSource: StreamDiagnostics] { monitor.streams }
    /// Progress on `settings.goal`, including the running session.
    public private(set) var goalProgress: GoalProgress?
    /// Spoken club name that the next swing will get.
    public private(set) var nextLabel: String?
    /// User-presentable; the UI clears it.
    public var errorMessage: String?
    /// Increments whenever stored sessions change, so lists can reload.
    public private(set) var storeRevision = 0
    /// Persisted on change.
    public var settings: UserSettings { didSet { if settings != oldValue { persistSettings() } } }

    public var swings: [SwingRecord] { session?.swings ?? [] }
    public var latestSwing: SwingRecord? { session?.swings.last }
    public var isActive: Bool { [.starting, .recording, .paused, .stopping].contains(state) }
    /// Active time so far, excluding pauses.
    public func elapsed(at date: Date = Date()) -> TimeInterval {
        accumulated + (segmentStart.map { date.timeIntervalSince($0) } ?? 0)
    }

    /// A forgotten recording stops itself after this long without a swing.
    public var autoStopInterval: TimeInterval = 15 * 60

    public let store: any SessionStoring
    private let analyzer: any SwingAnalyzing
    private let coach: any Coaching
    private let feedback: (any FeedbackDelivering)?
    private var realSources: [any MotionSource]
    private var simulatedSources: [any MotionSource]
    private var pipeline: SwingPipeline?
    private var activeSources: [any MotionSource] = []
    /// Feed batches to the pipeline, one task per source.
    private var consumers: [Task<Void, Never>] = []
    private var housekeeper: Task<Void, Never>?
    private var observerTasks: [Task<Void, Never>] = []
    private var accumulated: TimeInterval = 0
    private var segmentStart: Date?
    private var lastActivity: TimeInterval = 0
    /// iPhone monotonic clock, replaced in tests.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Starting, pausing, resuming, stopping and calibrating take time and must not overlap.
    private let lifecycle = Gate()
    /// Changes to stored sessions read, change and write back, so they take turns.
    private let library = Gate()
    private var bootstrapping: Task<Void, Never>?
    private var isBootstrapped = false
    private let checkpointInterval: TimeInterval = 15
    private var lastCheckpoint: (duration: TimeInterval, sources: [SensorSource]) = (0, [])
    private var isDrainingPause = false
    /// Set from a pause until the next resume, so also while a paused session is being stopped.
    private var pausedAt: TimeInterval?
    /// Clubs of the current session and when they came into use.
    private var clubLog: (session: UUID, changes: [(from: TimeInterval, club: Club)])?
    /// Sessions with data that live analysis has not seen.
    private var needsReanalysis: Set<UUID> = []
    /// Errors shown during this session. A full disk fails for every batch, and one message is enough.
    private var reportedErrors: Set<String> = []
    private var calibrationCollector: Task<[MotionSample], Never>?
    private var isCalibrationInterrupted = false
    private var saving: Task<Void, Never>?
    private let labels: (any ShotLabelListening)?
    private var monitor = StreamMonitor()
    /// Finished sessions of the same kind (real or simulated), for goal progress during a session.
    private var pastSessions: [SessionRecord] = []
    private static let maximumEvents = 1_000

    public init(store: any SessionStoring, analyzer: any SwingAnalyzing, coach: any Coaching,
                feedback: (any FeedbackDelivering)?, labels: (any ShotLabelListening)? = nil, sources: [any MotionSource],
                simulatedSources: [any MotionSource], settings: UserSettings = .init()) {
        self.store = store
        self.analyzer = analyzer
        self.coach = coach
        self.feedback = feedback
        self.labels = labels
        realSources = sources
        self.simulatedSources = simulatedSources
        self.settings = settings
    }

    private var currentSources: [any MotionSource] { settings.useSimulatedSensors ? simulatedSources : realSources }

    // MARK: Launch

    /// Loads persisted state, closes sessions interrupted by a crash, and begins observing devices.
    /// Happens once; every caller waits until it is done.
    public func bootstrap() async {
        let running = bootstrapping ?? Task { await load() }
        bootstrapping = running
        await running.value
    }

    private func load() async {
        isBootstrapped = true
        let interrupted = await lifecycle.run {
            do {
                let stored = try await store.loadSettings()
                hasLoadedSettings = true
                settings = stored
            } catch { report(error) }
            do { calibrations = try await store.loadCalibrations() } catch { report(error) }
            let interrupted = await closeInterruptedSessions()
            storeRevision += 1
            await refreshGoal()
            observeSources()
            return interrupted
        }
        // The recording may hold a swing that was still being analyzed.
        for id in interrupted { Task { await reanalyze(sessionID: id) } }
    }

    private func closeInterruptedSessions() async -> [UUID] {
        var closed: [UUID] = []
        do {
            for var stale in try await store.sessions() where stale.endDate == nil {
                stale.endDate = max(stale.swings.last?.date ?? stale.startDate,
                                    stale.startDate.addingTimeInterval(stale.activeDuration))
                try await store.save(stale)
                closed.append(stale.id)
            }
        } catch { report(error) }
        return closed
    }

    /// Switches between hardware and clearly labelled simulated sensors.
    public func setSimulated(_ enabled: Bool) {
        guard state == .idle, settings.useSimulatedSensors != enabled else { return }
        settings.useSimulatedSensors = enabled
        observeSources()
        Task { await refreshGoal() } // simulated sessions have their own progress
    }

    private func observeSources() {
        observerTasks.forEach { $0.cancel() }
        observerTasks = []
        devices = [:]
        for source in currentSources {
            let statuses = source.statusUpdates()
            observerTasks.append(Task { [weak self] in
                for await status in statuses {
                    guard !Task.isCancelled else { return }
                    self?.devices[status.source] = status
                }
            })
            if let remote = source as? any RemoteSessionProviding {
                let events = remote.remoteEvents()
                observerTasks.append(Task { [weak self] in
                    for await event in events {
                        guard !Task.isCancelled else { return }
                        await self?.handle(event)
                    }
                })
            }
        }
    }

    /// Asks for permissions and wakes devices.
    public func prepareDevices() async {
        for source in currentSources { await source.prepare() }
    }

    // MARK: Session

    public func start(club: Club) async {
        guard state == .idle else { return }
        await start(WatchSessionConfig(sessionID: UUID(), startDate: Date(), club: club, settings: settings), isRemote: false)
    }

    private func start(_ config: WatchSessionConfig, isRemote: Bool) async {
        await lifecycle.run { await begin(config, isRemote: isRemote) }
        // Asks for permission the first time, which must not keep the golfer from pausing or stopping.
        if session?.id == config.sessionID, state == .recording { await startLabels() }
    }

    private func begin(_ config: WatchSessionConfig, isRemote: Bool) async {
        guard state == .idle else { return }
        state = .starting
        currentPhase = nil
        monitor = StreamMonitor()
        nextLabel = nil
        reportedErrors = []
        pausedAt = nil
        let isSimulated = settings.useSimulatedSensors
        // The watch kept recording while this app was closed or had given up: continue that session, do not replace it.
        var earlier: SessionRecord?
        if isRemote {
            do { earlier = try await store.session(id: config.sessionID) } catch {
                report(error) // it may exist, so writing under its id could destroy it
                state = .idle
                return
            }
        }
        accumulated = earlier?.activeDuration ?? 0
        segmentStart = nil
        let clubs = (earlier.map { Self.clubs(in: $0) + [(uptime(), config.club)] }) ?? [(-.infinity, config.club)]
        clubLog = (config.sessionID, clubs)
        let pipeline = SwingPipeline(
            sessionID: config.sessionID, analyzer: analyzer,
            context: AnalysisContext(club: config.club, settings: settings, calibrations: isSimulated ? [:] : calibrations),
            anchorDate: earlier == nil ? config.startDate : Date(), anchorTime: earlier == nil ? nil : uptime(), clubs: clubs)
        self.pipeline = pipeline

        // Batches may arrive while slower sources are still starting, so the session exists first.
        let previousSession = session
        var record = earlier ?? SessionRecord(id: config.sessionID, startDate: config.startDate, club: config.club, isSimulated: isSimulated)
        record.club = config.club
        record.endDate = nil
        session = record
        var started: [any MotionSource] = []
        var failures: [String] = []
        for source in currentSources {
            // Subscribe before starting so no batch is lost.
            let stream = source.batches()
            do {
                try await source.start(config)
                started.append(source)
                // Ends when cancelled, after everything already sent.
                consumers.append(Task { [weak self] in
                    for await batch in stream { await self?.receive(batch, from: source) }
                })
            } catch { failures.append(error.localizedDescription) }
        }
        guard !started.isEmpty else {
            self.pipeline = nil
            session = previousSession
            state = .idle
            errorMessage = (["No motion sensor could start."] + failures).joined(separator: "\n")
            return
        }
        activeSources = started
        await saveSession()
        lastActivity = uptime()
        lastCheckpoint = (accumulated, record.sources)
        segmentStart = Date()
        state = .recording
        feedback?.sessionStarted(settings: settings)
        await refreshGoal()
        housekeeper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await self?.housekeeping()
            }
        }
    }

    public func pause() async {
        await lifecycle.run {
            guard state == .recording else { return }
            state = .paused
            pausedAt = uptime()
            accumulated = elapsed()
            segmentStart = nil
            isDrainingPause = true
            await forEachActiveSource { await $0.pause() }
            // Sources flush a final batch on pause; let the consumers drain it.
            try? await Task.sleep(for: .milliseconds(200))
            isDrainingPause = false
            guard let pipeline else { return }
            await record(pipeline.interrupt())
            currentPhase = nil
        }
    }

    public func resume() async {
        await lifecycle.run {
            guard state == .paused else { return }
            // First, so that the first batches count.
            monitor.resume()
            pausedAt = nil
            lastActivity = uptime()
            segmentStart = Date()
            state = .recording
            await forEachActiveSource { await $0.resume() }
        }
    }

    /// Together, so a slow watch does not hold up the other sensors.
    private func forEachActiveSource(_ action: @escaping @Sendable (any MotionSource) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            for source in activeSources { group.addTask { await action(source) } }
        }
    }

    /// Changes club for subsequent swings.
    public func changeClub(_ club: Club) async {
        nextLabel = nil // a spoken name belongs to the club it was said for
        await setClub(club)
    }

    private func setClub(_ club: Club) async {
        guard isActive, session?.club != club else { return }
        session?.club = club
        let now = uptime()
        clubLog?.changes.append((now, club))
        lastActivity = now
        await pipeline?.setClub(club, at: now)
        for case let remote as any RemoteSessionProviding in activeSources { await remote.changeClub(club) }
    }

    @discardableResult
    public func stop() async -> SessionRecord? { await lifecycle.run { await finish() } }

    private func finish() async -> SessionRecord? {
        guard state == .recording || state == .paused, let pipeline, let id = session?.id else { return nil }
        accumulated = elapsed()
        segmentStart = nil
        state = .stopping
        labels?.stop()
        housekeeper?.cancel()
        await forEachActiveSource { await $0.stop() }
        // Sources flush a final batch on stop; it may take a moment to arrive.
        try? await Task.sleep(for: .milliseconds(300))
        // Everything received must be analyzed and saved before the session ends, however slow the disk is.
        consumers.forEach { $0.cancel() }
        for consumer in consumers { await consumer.value }
        await housekeeper?.value
        consumers = []
        housekeeper = nil
        activeSources = []
        await record(pipeline.flush())
        await collectEvents(from: pipeline)
        if await pipeline.hasLateData { needsReanalysis.insert(id) }
        self.pipeline = nil
        currentPhase = nil
        liveRotation = [:]
        // Saved as finished before the slower work, in case the app is closed during it.
        session?.endDate = Date()
        session?.activeDuration = accumulated
        reportedErrors = []
        await saveSession()
        if needsReanalysis.contains(id) { await reanalyze(sessionID: id) }
        if let finished = session { session?.insights = await insights(for: finished) }
        await saveSession()
        await refreshGoal()
        feedback?.sessionStopped()
        state = .idle
        // More arrived in the meantime.
        if needsReanalysis.contains(id) { Task { await reanalyze(sessionID: id) } }
        return session
    }

    private func receive(_ incoming: MotionBatch, from source: any MotionSource) async {
        guard isActive, let pipeline, let id = session?.id, incoming.sessionID == id else { return }
        var batch = incoming
        if let pausedAt, !isDrainingPause {
            // A sensor that was out of reach may still deliver what it recorded before the pause.
            batch.samples.removeAll { !($0.timestamp <= pausedAt) }
            guard !batch.samples.isEmpty else { return }
            needsReanalysis.insert(id)
        }
        if let last = batch.samples.last { liveRotation[batch.source] = last.rotationRateMagnitude }
        if session?.sources.contains(batch.source) == false { session?.sources.append(batch.source) }
        if settings.keepRawRecordings {
            do { try await store.appendRaw(batch) } catch { reportOnce(error) }
        }
        let offset = await source.clockOffset()
        monitor.receive(batch, offset: offset, now: uptime())
        await pipeline.setClockOffset(offset, for: batch.source)
        let swings = await pipeline.ingest(batch)
        currentPhase = await pipeline.currentPhase
        await collectEvents(from: pipeline)
        await record(swings)
    }

    private func collectEvents(from pipeline: SwingPipeline) async {
        let new = await pipeline.takeEvents()
        guard !new.isEmpty, session != nil else { return }
        // Computed first: reading the session while changing it is an access conflict.
        let events = Self.trimmed((session?.events ?? []) + new)
        session?.events = events
    }

    /// Drops the oldest rejections first; they are the most numerous and the least telling.
    static func trimmed(_ events: [DetectionEvent]) -> [DetectionEvent] {
        var excess = events.count - maximumEvents
        guard excess > 0 else { return events }
        let kept = events.filter { event in
            guard excess > 0, event.kind == .rejected else { return true }
            excess -= 1
            return false
        }
        return Array(kept.suffix(maximumEvents))
    }

    private func record(_ swings: [SwingRecord]) async {
        guard !swings.isEmpty, session != nil else { return }
        lastActivity = uptime()
        var summaries: [SwingSummary] = []
        for var swing in swings {
            // Already there when a session is continued.
            guard !self.swings.contains(where: { abs($0.timeline.impact - swing.timeline.impact) < Self.sameSwing }) else { continue }
            swing.index = self.swings.count + 1 // deletions may have renumbered
            swing.label = nextLabel
            session?.swings.append(swing)
            updateGoal()
            feedback?.swingCompleted(swing, settings: settings)
            summaries.append(summary(for: swing))
        }
        guard !summaries.isEmpty else { return }
        session?.activeDuration = elapsed()
        await saveSession()
        for summary in summaries {
            for case let remote as any RemoteSessionProviding in activeSources { await remote.send(summary) }
        }
    }

    /// Impacts closer than this, in seconds, belong to one swing.
    private static let sameSwing: TimeInterval = 0.5

    private func summary(for swing: SwingRecord) -> SwingSummary {
        let targets = settings.targets(for: swing.club)
        let tempo = swing.value(.tempoRatio)
        return SwingSummary(count: swings.count, tempoRatio: tempo,
                            isOnTarget: tempo.map { abs($0 - targets.tempoRatio) <= targets.tempoTolerance },
                            path: swing.path, goal: goalProgress)
    }

    private func housekeeping() async {
        guard state == .recording else { return }
        if uptime() - lastActivity > autoStopInterval {
            await stopDetached()
        } else { await checkpoint() }
    }

    /// Keeps sensors and duration on disk, so a session the system kills still shows what was recorded.
    private func checkpoint() async {
        guard state == .recording, let sources = session?.sources else { return }
        let duration = elapsed()
        guard duration - lastCheckpoint.duration >= checkpointInterval || sources != lastCheckpoint.sources else { return }
        lastCheckpoint = (duration, sources)
        session?.activeDuration = duration
        // Not a change worth reloading lists for.
        await saveSession(isVisible: false)
    }

    /// `stop()` waits for the housekeeping task, so it must not run inside it.
    private func stopDetached() async { Task { await self.stop() } }

    // MARK: Remote (watch) events

    private func handle(_ event: RemoteSessionEvent) async {
        switch event {
        case .start(let config):
            // The golfer has moved on to practice.
            if case .calibrating = state { isCalibrationInterrupted = true; calibrationCollector?.cancel() }
            if state != .recording, state != .paused { await start(config, isRemote: true) }
        case .pause(let id) where id == session?.id: await pause()
        case .resume(let id) where id == session?.id: await resume()
        case .stop(let id) where id == session?.id: await stop()
        case .missedSwing(let id, let time) where id == session?.id: await flagMissedSwing(at: time)
        // On its own, because analysis takes a while and the next event may be a pause.
        case .imported(let config, let batches, let stored): Task { stored(await importBatches(batches, config: config)) }
        default: break
        }
    }

    /// Backfills a session with data that reached the iPhone after the fact. False when it could not be stored.
    @discardableResult
    public func importBatches(_ batches: [MotionBatch], config: WatchSessionConfig) async -> Bool {
        let id = config.sessionID
        guard !config.isCalibration else { return true }
        if isActive, session?.id == id {
            var isStored = true
            do { for batch in batches { try await store.appendRaw(batch) } } catch { reportOnce(error); isStored = false }
            needsReanalysis.insert(id)
            // Analyzed when the session stops.
            if !isActive || session?.id != id { await reanalyze(sessionID: id) }
            return isStored
        }
        return await library.run {
            var isStored = true
            do {
                let times = batches.flatMap { [$0.samples.first?.timestamp, $0.samples.last?.timestamp].compactMap { $0 } }
                let end = config.startDate.addingTimeInterval((times.max() ?? 0) - (times.min() ?? 0))
                let stored = try await store.session(id: id)
                var record = (session?.id == id ? session : stored)
                    ?? SessionRecord(id: id, startDate: config.startDate, club: config.club, isSimulated: batches.contains(where: \.isSimulated))
                record.endDate = max(record.endDate ?? end, end)
                if session?.id == id { session?.endDate = record.endDate }
                // Before the recording, so that running out of space halfway leaves a session that can be found.
                try await store.save(record)
                for batch in batches { try await store.appendRaw(batch) }
            } catch { report(error); isStored = false }
            await analyzeAgain(id)
            return isStored
        }
    }

    /// Recomputes swings from raw recordings, keeping golfer edits on matching swings.
    public func reanalyze(sessionID: UUID) async {
        // Live analysis would report the same swings again.
        guard state == .stopping || !isActive || session?.id != sessionID else {
            needsReanalysis.insert(sessionID)
            return
        }
        await library.run { await analyzeAgain(sessionID) }
    }

    private func analyzeAgain(_ id: UUID) async {
        needsReanalysis.remove(id)
        do {
            guard let before = try await current(id) else { return }
            var context = AnalysisContext(club: before.club, settings: settings, calibrations: before.isSimulated ? [:] : calibrations)
            for source in currentSources { context.clockOffsets[source.source] = await source.clockOffset() }
            let clubs = clubLog?.session == id ? clubLog?.changes ?? [] : Self.clubs(in: before)
            let found = try await SwingPipeline.reanalyze(sessionID: id, in: store, analyzer: analyzer, context: context,
                                                          startDate: before.startDate, isSimulated: before.isSimulated, clubs: clubs)
            guard let times = found.times else { return }
            // Read again, because the golfer may have edited it meanwhile.
            guard var record = try await current(id) else { return }
            record.merge(found.swings, within: Self.sameSwing)
            record.events = Self.trimmed((found.events + (record.events ?? []).filter { $0.kind == .flaggedFalse || $0.kind == .flaggedMissed })
                .sorted { $0.time < $1.time })
            record.sources = SensorSource.allCases.filter { found.sources.contains($0) || record.sources.contains($0) }
            if record.activeDuration == 0 { record.activeDuration = times.upperBound - times.lowerBound }
            await update(record, refreshesInsights: true)
        } catch { report(error) }
    }

    /// Club changes as far as the swings of a stored session show them.
    static func clubs(in record: SessionRecord) -> [(from: TimeInterval, club: Club)] {
        var changes: [(from: TimeInterval, club: Club)] = []
        var previous: SwingRecord?
        for swing in record.swings.sorted(by: { $0.timeline.impact < $1.timeline.impact }) {
            if swing.club != changes.last?.club {
                changes.append((previous.map { ($0.timeline.finish + swing.timeline.address) / 2 } ?? -.infinity, swing.club))
            }
            previous = swing
        }
        guard let previous else { return [(-.infinity, record.club)] }
        if record.club != previous.club { changes.append((previous.timeline.finish, record.club)) }
        return changes
    }

    // MARK: Editing

    public func setPracticeSwing(_ isPractice: Bool, swing: SwingRecord) async {
        await edit(swing.sessionID) { record in
            for i in record.swings.indices where record.swings[i].id == swing.id { record.swings[i].isPracticeSwing = isPractice }
        }
    }

    /// Removes a false detection.
    public func deleteSwing(_ swing: SwingRecord) async {
        await edit(swing.sessionID) { record in
            guard record.swings.contains(where: { $0.id == swing.id }) else { return } // tapped twice
            record.swings.removeAll { $0.id == swing.id }
            record.removedImpacts.append(swing.timeline.impact)
            record.events = (record.events ?? []) + [DetectionEvent(
                time: swing.timeline.impact, source: nil, kind: .flaggedFalse, value: swing.confidence)]
            for i in record.swings.indices { record.swings[i].index = i + 1 }
        }
    }

    public func deleteSession(id: UUID) async {
        await library.run {
            guard !(isActive && session?.id == id) else { return }
            await saving?.value
            do {
                try await store.deleteSession(id: id)
                needsReanalysis.remove(id)
                if session?.id == id { session = nil }
                storeRevision += 1
            } catch { report(error) }
        }
        await refreshGoal()
    }

    /// Erases sessions, recordings, calibrations and settings.
    public func deleteAllData() async {
        await library.run {
            guard state == .idle else { return }
            await saving?.value
            await settingsTask?.value
            do {
                try await store.deleteAllData()
                needsReanalysis = []
                session = nil
                calibrations = [:]
                let wasSimulated = settings.useSimulatedSensors
                settings = UserSettings()
                goalProgress = nil
                // Otherwise events already sent by the watch would be lost.
                if wasSimulated { observeSources() }
                storeRevision += 1
            } catch { report(error) }
        }
    }

    private func edit(_ sessionID: UUID, _ change: @MainActor (inout SessionRecord) -> Void) async {
        if isActive, session?.id == sessionID {
            // Memory is ahead of the store while recording, and nothing else may delay this.
            if var record = session { change(&record); session = record }
            await saveSession()
        } else {
            await library.run {
                do {
                    guard var record = try await current(sessionID) else { return }
                    change(&record)
                    await update(record, refreshesInsights: true)
                } catch { report(error) }
            }
        }
        await refreshGoal()
    }

    /// The session in memory when it is that one, since it is never older than the stored copy.
    private func current(_ id: UUID) async throws -> SessionRecord? {
        if let session, session.id == id { return session }
        let stored = try await store.session(id: id)
        if let session, session.id == id { return session }
        return stored
    }

    /// Call right after changing what `current` returned, without waiting in between.
    private func update(_ record: SessionRecord, refreshesInsights: Bool) async {
        var record = record
        if session?.id == record.id { session = record }
        if refreshesInsights {
            record.insights = await insights(for: record)
            if session?.id == record.id { session?.insights = record.insights }
        }
        if session?.id == record.id { await saveSession() } else { await persist(record) }
    }

    /// Notes that a swing just made was not counted. The time helps find it in the recording.
    /// `time` is on the iPhone clock; nil means just now.
    public func flagMissedSwing(at time: TimeInterval? = nil) async {
        guard state == .recording || state == .paused, let id = session?.id else { return }
        let time = time ?? monitor.streams.values.compactMap(\.lastSampleTime).max() ?? uptime()
        lastActivity = uptime()
        await edit(id) { $0.events = Self.trimmed(($0.events ?? []) + [DetectionEvent(time: time, source: nil, kind: .flaggedMissed)]) }
        // Tells the watch that practice goes on; its own time limit cannot see swings that nothing detected.
        let latest = swings.last.map(summary(for:)) ?? SwingSummary(count: 0, tempoRatio: nil, isOnTarget: nil, goal: goalProgress)
        for case let remote as any RemoteSessionProviding in activeSources { await remote.send(latest) }
    }

    public func setLabel(_ label: String?, swing: SwingRecord) async {
        let text = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        await edit(swing.sessionID) { record in
            for i in record.swings.indices where record.swings[i].id == swing.id { record.swings[i].label = text?.isEmpty == false ? text : nil }
        }
    }

    /// Where the ball started. nil clears the mark.
    public func setStartLine(_ line: StartLine?, swing: SwingRecord) async {
        await edit(swing.sessionID) { record in
            for i in record.swings.indices where record.swings[i].id == swing.id { record.swings[i].startLine = line }
        }
    }

    /// The golfer's name for a session. Empty goes back to the automatic one.
    public func setTitle(_ title: String, sessionID: UUID) async {
        await edit(sessionID) { $0.notes = title.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    // MARK: Goals and history

    public var drills: [Drill] { coach.drills }

    /// Normal ranges for one kind of stroke. Pass sessions of one kind, real or simulated.
    public func usual(for stroke: StrokeType, in sessions: [SessionRecord]) -> [UsualRange] {
        coach.usual(for: stroke, sessions: sessions)
    }

    /// Choosing a goal restarts its count; nil clears it.
    public func setGoal(_ kind: PracticeGoal.Kind?) async {
        settings.goal = kind.map { PracticeGoal(kind: $0, startDate: Date()) }
        await refreshGoal()
    }

    private func refreshGoal() async {
        let isSimulated = session.map { isActive ? $0.isSimulated : settings.useSimulatedSensors } ?? settings.useSimulatedSensors
        // Older sessions cannot count, and this list is gone through after every swing.
        pastSessions = settings.goal == nil ? [] : ((try? await store.sessions()) ?? []).filter { past in
            past.isSimulated == isSimulated && past.swings.contains { $0.date >= settings.goal?.startDate ?? .distantFuture }
        }
        updateGoal()
    }

    private func updateGoal() {
        guard let goal = settings.goal else { goalProgress = nil; return }
        let current = isActive ? session : nil
        goalProgress = coach.progress(for: goal, sessions: pastSessions.filter { $0.id != current?.id } + (current.map { [$0] } ?? []),
                                      settings: settings)
    }

    // MARK: Spoken labels

    private func startLabels() async {
        guard settings.audio.spokenLabelsEnabled, !settings.useSimulatedSensors, let labels else { return }
        do {
            try await labels.start { [weak self] label, club in
                guard let self, self.isActive else { return }
                self.nextLabel = label
                Task { await self.setClub(club) }
            }
            // Ended while permission was being asked.
            if state != .recording, state != .paused { labels.stop() }
        } catch { report(error) }
    }

    // MARK: Diagnostics and tuning

    /// Source-specific details, such as the state of the watch link.
    public func deviceDetails() async -> [SensorSource: [DiagnosticItem]] {
        var result: [SensorSource: [DiagnosticItem]] = [:]
        for source in currentSources { result[source.source] = await source.diagnostics() }
        return result
    }

    /// Runs detection again on a stored recording with the given settings, without changing the session.
    public func previewDetection(sessionID: UUID, settings: UserSettings) async throws -> (swings: [SwingRecord], events: [DetectionEvent]) {
        guard let record = try await store.session(id: sessionID) else { throw SwingError.invalidState("The session was not found.") }
        let context = AnalysisContext(club: record.club, settings: settings, calibrations: record.isSimulated ? [:] : calibrations)
        let found = try await SwingPipeline.reanalyze(sessionID: sessionID, in: store, analyzer: analyzer, context: context,
                                                      startDate: record.startDate, isSimulated: record.isSimulated, clubs: Self.clubs(in: record))
        guard found.times != nil else { throw SwingError.invalidState("This session has no raw recording.") }
        return (found.swings, found.events)
    }

    // MARK: Backup

    /// Adds the sessions of a backup file and returns how many were new.
    @discardableResult
    public func restore(from url: URL) async throws -> Int {
        guard !isActive else { throw SwingError.invalidState("End your session before restoring a backup.") }
        await settingsTask?.value
        let result: Result<Int, any Error>
        do { result = .success(try await store.restore(from: url)) } catch { result = .failure(error) }
        // Some sessions may have been added before a failure.
        storeRevision += 1
        if let stored = try? await store.loadCalibrations() { calibrations = stored }
        if hasLoadedSettings, let stored = try? await store.loadSettings(), stored != settings {
            settings = stored
            observeSources()
        }
        await refreshGoal()
        return try result.get()
    }

    // MARK: Calibration

    /// Records ~2.5 s of stillness at address. The UI runs any countdown first.
    @discardableResult
    public func calibrate(_ source: SensorSource) async -> SensorCalibration? {
        guard state == .idle else { return nil }
        return await lifecycle.run {
            guard state == .idle, let device = currentSources.first(where: { $0.source == source }) else { return nil }
            state = .calibrating(source)
            isCalibrationInterrupted = false
            defer { state = .idle; calibrationCollector = nil }
            do {
                await device.prepare()
                let stream = device.batches()
                try await device.start(WatchSessionConfig(sessionID: UUID(), startDate: Date(), club: .iron, settings: settings,
                                                          isCalibration: true))
                let collector = Task {
                    var samples: [MotionSample] = []
                    for await batch in stream {
                        samples += batch.samples
                        if let a = samples.first, let b = samples.last, b.timestamp - a.timestamp >= 2.5 { break }
                    }
                    return samples
                }
                calibrationCollector = collector
                if isCalibrationInterrupted { collector.cancel() }
                let timeout = Task {
                    try await Task.sleep(for: .seconds(8))
                    collector.cancel()
                }
                let samples = await collector.value
                timeout.cancel()
                await device.stop()
                if isCalibrationInterrupted {
                    throw SwingError.calibrationFailed("Calibration stopped because a session started on your watch.")
                }
                let calibration = try analyzer.calibrate(source: source, samples: samples)
                if !settings.useSimulatedSensors {
                    try await store.saveCalibration(calibration)
                    calibrations[source] = calibration
                }
                return calibration
            } catch {
                report(error)
                return nil
            }
        }
    }

    // MARK: Helpers

    private func insights(for record: SessionRecord) async -> [CoachingInsight] {
        let history = ((try? await store.sessions()) ?? [])
            .filter { $0.id != record.id && $0.startDate < record.startDate && $0.isSimulated == record.isSimulated }
        return coach.insights(for: record, history: history, settings: settings)
    }

    private func persist(_ record: SessionRecord) async {
        do {
            try await store.save(record)
            storeRevision += 1
        } catch { report(error) }
    }

    /// Saves the current session as it is when its turn comes, so that a save never overwrites a newer one.
    private func saveSession(isVisible: Bool = true) async {
        guard let snapshot = session else { return }
        let previous = saving
        let task = Task {
            await previous?.value
            let latest = session.flatMap { $0.id == snapshot.id ? $0 : nil } ?? snapshot
            do {
                try await store.save(latest)
                if isVisible { storeRevision += 1 }
            } catch { reportOnce(error) }
        }
        saving = task
        await task.value
    }

    private func persistSettings() {
        guard isBootstrapped else { return }
        guard hasLoadedSettings else {
            // Writing now would replace settings that exist but could not be read, for example before the first unlock.
            errorMessage = "Your saved settings could not be read, so this change is not kept. Close Swingwright and open it again."
            return
        }
        let snapshot = settings
        let previous = settingsTask
        settingsTask = Task { [weak self] in
            await previous?.value // keep writes in order
            do { try await self?.store.saveSettings(snapshot) } catch { self?.report(error) }
        }
    }

    private var hasLoadedSettings = false
    private var settingsTask: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.ferdinandpaloma.swingwright", category: "Practice")

    private func report(_ error: any Error) {
        Self.logger.error("\(error.localizedDescription, privacy: .public)")
        errorMessage = error.localizedDescription
    }

    private func reportOnce(_ error: any Error) {
        if !isActive || reportedErrors.insert(error.localizedDescription).inserted { report(error) }
    }
}

extension SessionRecord {
    /// Takes over newly found swings but keeps what the golfer did with matching ones: identity, club, label, starting
    /// direction, practice mark. Swings the golfer already saw stay even when they were not found again; removed ones stay removed.
    mutating func merge(_ found: [SwingRecord], within tolerance: TimeInterval) {
        var old = swings, merged: [SwingRecord] = []
        for var swing in found {
            let impact = swing.timeline.impact
            guard !removedImpacts.contains(where: { abs($0 - impact) < tolerance }) else { continue }
            let nearest = old.indices.min { abs(old[$0].timeline.impact - impact) < abs(old[$1].timeline.impact - impact) }
            if let nearest, abs(old[nearest].timeline.impact - impact) < tolerance {
                let match = old.remove(at: nearest)
                swing.id = match.id
                swing.club = match.club
                swing.isPracticeSwing = match.isPracticeSwing
                swing.label = match.label
                swing.startLine = match.startLine
            }
            merged.append(swing)
        }
        swings = (merged + old).sorted { $0.timeline.impact < $1.timeline.impact }
        for i in swings.indices { swings[i].index = i + 1 }
    }
}
