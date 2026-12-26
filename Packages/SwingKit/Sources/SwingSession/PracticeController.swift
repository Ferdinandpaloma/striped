import Foundation
import Observation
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
    private var sessionTasks: [Task<Void, Never>] = []
    private var observerTasks: [Task<Void, Never>] = []
    private var accumulated: TimeInterval = 0
    private var segmentStart: Date?
    private var lastActivity = Date()
    private var isBootstrapped = false
    private let checkpointInterval: TimeInterval = 15
    private var lastCheckpoint: (duration: TimeInterval, sources: [SensorSource]) = (0, [])
    private var isDrainingPause = false

    public init(store: any SessionStoring, analyzer: any SwingAnalyzing, coach: any Coaching,
                feedback: (any FeedbackDelivering)?, sources: [any MotionSource],
                simulatedSources: [any MotionSource], settings: UserSettings = .init()) {
        self.store = store
        self.analyzer = analyzer
        self.coach = coach
        self.feedback = feedback
        realSources = sources
        self.simulatedSources = simulatedSources
        self.settings = settings
    }

    private var currentSources: [any MotionSource] { settings.useSimulatedSensors ? simulatedSources : realSources }

    // MARK: Launch

    /// Loads persisted state, closes sessions interrupted by a crash, and begins observing devices.
    public func bootstrap() async {
        guard !isBootstrapped else { return }
        isBootstrapped = true
        do {
            settings = try await store.loadSettings()
            calibrations = try await store.loadCalibrations()
            for var stale in try await store.sessions() where stale.endDate == nil {
                stale.endDate = max(stale.swings.last?.date ?? stale.startDate,
                                    stale.startDate.addingTimeInterval(stale.activeDuration))
                try await store.save(stale)
            }
            storeRevision += 1
        } catch { report(error) }
        observeSources()
    }

    /// Switches between hardware and clearly labelled simulated sensors.
    public func setSimulated(_ enabled: Bool) {
        guard !isActive, settings.useSimulatedSensors != enabled else { return }
        settings.useSimulatedSensors = enabled
        observeSources()
    }

    private func observeSources() {
        observerTasks.forEach { $0.cancel() }
        observerTasks = []
        devices = [:]
        for source in currentSources {
            observerTasks.append(Task { [weak self] in
                for await status in source.statusUpdates() {
                    guard !Task.isCancelled else { return }
                    self?.devices[status.source] = status
                }
            })
            if let remote = source as? any RemoteSessionProviding {
                observerTasks.append(Task { [weak self] in
                    for await event in remote.remoteEvents() {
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
        await start(WatchSessionConfig(sessionID: UUID(), startDate: Date(), club: club, settings: settings))
    }

    private func start(_ config: WatchSessionConfig) async {
        guard state == .idle else { return }
        state = .starting
        accumulated = 0
        segmentStart = nil
        currentPhase = nil
        let isSimulated = settings.useSimulatedSensors
        let pipeline = SwingPipeline(
            sessionID: config.sessionID, analyzer: analyzer,
            context: AnalysisContext(club: config.club, settings: settings, calibrations: isSimulated ? [:] : calibrations),
            anchorDate: config.startDate)
        self.pipeline = pipeline

        // Batches may arrive while slower sources are still starting, so the session exists first.
        let previousSession = session
        session = SessionRecord(id: config.sessionID, startDate: config.startDate, club: config.club, isSimulated: isSimulated)
        var started: [any MotionSource] = []
        var failures: [String] = []
        for source in currentSources {
            // Subscribe before starting so no batch is lost.
            let stream = source.batches()
            do {
                try await source.start(config)
                started.append(source)
                sessionTasks.append(Task { [weak self] in
                    for await batch in stream {
                        guard !Task.isCancelled else { return }
                        await self?.receive(batch, from: source)
                    }
                })
            } catch { failures.append(error.localizedDescription) }
        }
        guard !started.isEmpty else {
            sessionTasks = []
            self.pipeline = nil
            session = previousSession
            state = .idle
            errorMessage = (["No motion sensor could start."] + failures).joined(separator: "\n")
            return
        }
        activeSources = started
        if let session { await persist(session) }
        lastActivity = Date()
        lastCheckpoint = (0, [])
        segmentStart = Date()
        state = .recording
        feedback?.sessionStarted(settings: settings)
        sessionTasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await self?.housekeeping()
            }
        })
    }

    public func pause() async {
        guard state == .recording else { return }
        state = .paused
        accumulated = elapsed()
        segmentStart = nil
        isDrainingPause = true
        // Together, so a slow watch does not keep the other sensors running.
        await withTaskGroup(of: Void.self) { group in
            for source in activeSources { group.addTask { await source.pause() } }
        }
        // Sources flush a final batch on pause; let the consumers drain it.
        try? await Task.sleep(for: .milliseconds(200))
        isDrainingPause = false
        guard state == .paused, let pipeline else { return }
        await record(pipeline.interrupt())
        currentPhase = nil
    }

    public func resume() async {
        guard state == .paused else { return }
        for source in activeSources { await source.resume() }
        lastActivity = Date()
        segmentStart = Date()
        state = .recording
    }

    /// Changes club for subsequent swings.
    public func changeClub(_ club: Club) async {
        guard isActive else { return }
        session?.club = club
        await pipeline?.setClub(club)
        for case let remote as any RemoteSessionProviding in activeSources { await remote.changeClub(club) }
    }

    @discardableResult
    public func stop() async -> SessionRecord? {
        guard state == .recording || state == .paused, let pipeline else { return nil }
        accumulated = elapsed()
        segmentStart = nil
        state = .stopping
        for source in activeSources { await source.stop() }
        // Sources flush a final batch on stop; let the consumers drain it.
        try? await Task.sleep(for: .milliseconds(300))
        sessionTasks.forEach { $0.cancel() }
        sessionTasks = []
        activeSources = []
        await record(pipeline.flush())
        let hasLateData = await pipeline.hasLateData
        if hasLateData || needsReanalysis, let id = session?.id { await reanalyze(sessionID: id) }
        self.pipeline = nil
        currentPhase = nil
        liveRotation = [:]
        if var finished = session {
            finished.endDate = Date()
            finished.activeDuration = accumulated
            finished.insights = await insights(for: finished)
            session = finished
            await persist(finished)
        }
        feedback?.sessionStopped()
        state = .idle
        return session
    }

    private func receive(_ batch: MotionBatch, from source: any MotionSource) async {
        guard [.starting, .recording, .stopping].contains(state) || isDrainingPause, let pipeline, batch.sessionID == session?.id else { return }
        if let last = batch.samples.last { liveRotation[batch.source] = last.rotationRateMagnitude }
        if session?.sources.contains(batch.source) == false { session?.sources.append(batch.source) }
        if settings.keepRawRecordings {
            do { try await store.appendRaw(batch) } catch { report(error) }
        }
        await pipeline.setClockOffset(await source.clockOffset(), for: batch.source)
        let swings = await pipeline.ingest(batch)
        currentPhase = await pipeline.currentPhase
        await record(swings)
    }

    private func record(_ swings: [SwingRecord]) async {
        guard !swings.isEmpty, session != nil else { return }
        lastActivity = Date()
        for var swing in swings {
            swing.index = self.swings.count + 1 // deletions may have renumbered
            session?.swings.append(swing)
            feedback?.swingCompleted(swing, settings: settings)
            let summary = summary(for: swing)
            for case let remote as any RemoteSessionProviding in activeSources { await remote.send(summary) }
        }
        session?.activeDuration = elapsed()
        if let session { await persist(session) }
    }

    private func summary(for swing: SwingRecord) -> SwingSummary {
        let targets = settings.targets(for: swing.club)
        let tempo = swing.value(.tempoRatio)
        return SwingSummary(count: swings.count, tempoRatio: tempo,
                            isOnTarget: tempo.map { abs($0 - targets.tempoRatio) <= targets.tempoTolerance })
    }

    private func housekeeping() async {
        guard state == .recording else { return }
        if Date().timeIntervalSince(lastActivity) > autoStopInterval {
            await stopDetached()
        } else { await checkpoint() }
    }

    /// Keeps sensors and duration on disk, so a session the system kills still shows what was recorded.
    private func checkpoint() async {
        guard var record = session, state == .recording else { return }
        record.activeDuration = elapsed()
        let isDue = record.activeDuration - lastCheckpoint.duration >= checkpointInterval
        guard isDue || record.sources != lastCheckpoint.sources else { return }
        lastCheckpoint = (record.activeDuration, record.sources)
        // Not a change worth reloading lists for.
        do { try await store.save(record) } catch { report(error) }
    }

    /// `stop()` cancels the housekeeping task, so it must not run inside it.
    private func stopDetached() async { Task { await self.stop() } }

    // MARK: Remote (watch) events

    private func handle(_ event: RemoteSessionEvent) async {
        switch event {
        case .start(let config) where state == .idle: await start(config)
        case .pause(let id) where id == session?.id: await pause()
        case .resume(let id) where id == session?.id: await resume()
        case .stop(let id) where id == session?.id: await stop()
        case .imported(let config, let batches): await importBatches(batches, config: config)
        default: break
        }
    }

    /// Backfills a session with data that reached the iPhone after the fact.
    public func importBatches(_ batches: [MotionBatch], config: WatchSessionConfig) async {
        do {
            for batch in batches { try await store.appendRaw(batch) }
            // The live session is reanalyzed when it stops.
            if isActive, session?.id == config.sessionID { needsReanalysis = true; return }
            let times = batches.flatMap { [$0.samples.first?.timestamp, $0.samples.last?.timestamp].compactMap { $0 } }
            let end = config.startDate.addingTimeInterval((times.max() ?? 0) - (times.min() ?? 0))
            var record = try await store.session(id: config.sessionID)
                ?? SessionRecord(id: config.sessionID, startDate: config.startDate, club: config.club,
                                 isSimulated: batches.contains(where: \.isSimulated))
            record.endDate = max(record.endDate ?? end, end)
            if session?.id == record.id { session?.endDate = record.endDate }
            try await store.save(record)
        } catch { report(error); return }
        await reanalyze(sessionID: config.sessionID)
    }

    private var needsReanalysis = false

    /// Recomputes swings from raw recordings, keeping golfer edits on matching swings.
    public func reanalyze(sessionID: UUID) async {
        needsReanalysis = false
        do {
            let isCurrent = session?.id == sessionID
            let stored = try await store.session(id: sessionID)
            guard var record = isCurrent ? session : stored else { return }
            let capture = try await store.rawCapture(sessionID: sessionID)
            guard !capture.streams.isEmpty else { return }
            var context = AnalysisContext(club: record.club, settings: settings,
                                          calibrations: record.isSimulated ? [:] : calibrations)
            for source in currentSources { context.clockOffsets[source.source] = await source.clockOffset() }
            var swings = await SwingPipeline.reanalyze(capture, sessionID: sessionID, analyzer: analyzer, context: context,
                                                       startDate: record.startDate, isSimulated: record.isSimulated)
            swings.removeAll { swing in record.removedImpacts.contains { abs($0 - swing.timeline.impact) < 0.5 } }
            for i in swings.indices {
                swings[i].index = i + 1
                guard let old = record.swings.first(where: {
                    abs($0.timeline.impact - swings[i].timeline.impact) < 0.5
                }) else { continue }
                swings[i].id = old.id
                swings[i].club = old.club
                swings[i].isPracticeSwing = old.isPracticeSwing
            }
            // Never lose swings the golfer already saw.
            guard swings.count >= record.swings.count else { return }
            record.swings = swings
            record.sources = SensorSource.allCases.filter { capture.streams[$0] != nil }
            if record.activeDuration == 0 {
                let times = capture.streams.values.flatMap { [$0.first?.timestamp, $0.last?.timestamp].compactMap { $0 } }
                record.activeDuration = (times.max() ?? 0) - (times.min() ?? 0)
            }
            record.insights = await insights(for: record)
            if isCurrent { session = record }
            await persist(record)
        } catch { report(error) }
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
            record.swings.removeAll { $0.id == swing.id }
            record.removedImpacts.append(swing.timeline.impact)
            for i in record.swings.indices { record.swings[i].index = i + 1 }
        }
    }

    public func deleteSession(id: UUID) async {
        guard !(isActive && session?.id == id) else { return }
        do {
            try await store.deleteSession(id: id)
            if session?.id == id { session = nil }
            storeRevision += 1
        } catch { report(error) }
    }

    /// Erases sessions, recordings, calibrations and settings.
    public func deleteAllData() async {
        guard !isActive else { return }
        do {
            try await store.deleteAllData()
            session = nil
            calibrations = [:]
            settings = UserSettings()
            observeSources()
            storeRevision += 1
        } catch { report(error) }
    }

    private func edit(_ sessionID: UUID, _ change: (inout SessionRecord) -> Void) async {
        do {
            let stored = try await store.session(id: sessionID)
            guard var record = session?.id == sessionID ? session : stored else { return }
            change(&record)
            if !isActive { record.insights = await insights(for: record) }
            if session?.id == sessionID { session = record }
            await persist(record)
        } catch { report(error) }
    }

    // MARK: Calibration

    /// Records ~2.5 s of stillness at address. The UI runs any countdown first.
    @discardableResult
    public func calibrate(_ source: SensorSource) async -> SensorCalibration? {
        guard state == .idle, let device = currentSources.first(where: { $0.source == source }) else { return nil }
        state = .calibrating(source)
        defer { state = .idle }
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
            let timeout = Task {
                try await Task.sleep(for: .seconds(8))
                collector.cancel()
            }
            let samples = await collector.value
            timeout.cancel()
            await device.stop()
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

    private func persistSettings() {
        guard isBootstrapped else { return }
        let snapshot = settings
        let previous = settingsTask
        settingsTask = Task { [weak self] in
            await previous?.value // keep writes in order
            do { try await self?.store.saveSettings(snapshot) } catch { self?.report(error) }
        }
    }

    private var settingsTask: Task<Void, Never>?

    private func report(_ error: any Error) { errorMessage = error.localizedDescription }
}
