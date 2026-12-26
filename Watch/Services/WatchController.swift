import Foundation
import Observation
import SwingCore
import SwingSimulation
import WatchKit

/// Connects sensors, workout, link and UI. Decisions live in `SessionMachine` and the other pure types.
@MainActor @Observable
final class WatchController {
    static let shared = WatchController()

    private(set) var phase: SessionMachine.Phase = .idle
    private(set) var config: WatchSessionConfig?
    private(set) var tally = SwingTally()
    private(set) var timer = ActiveTimer()
    private(set) var isPhoneReachable = false
    private(set) var pendingCount = 0
    private(set) var sampleRate: Double?
    /// True when nothing keeps the app alive with the wrist down.
    private(set) var recordsOnlyWhileAwake = false
    /// Recording, but Core Motion delivers nothing.
    private(set) var isMotionMissing = false
    private(set) var isSimulatedSession = false
    /// User-presentable; cleared by the UI.
    var alertMessage: String?
    var club: Club { didSet { if club != oldValue { savePreferredClub() } } }
    var useSimulation = false

    let isMotionAvailable: Bool
    let isSimulationAvailable: Bool
    /// The iPhone is recording a few seconds of stillness at address.
    var isCalibrating: Bool { phase != .idle && config?.isCalibration == true }
    var notice: WatchNotice? {
        guard !isSimulatedSession else { return nil }
        return WatchNotice(isRecording: phase == .recording || phase == .paused, isMotionDenied: MotionRecorder.isDenied,
                           isMotionMissing: isMotionMissing, recordsOnlyWhileAwake: recordsOnlyWhileAwake || (phase == .idle && isMotionAvailable && isWorkoutDenied),
                           isPhoneReachable: isPhoneReachable, pendingCount: pendingCount)
    }
    var canStart: Bool { phase == .idle && (isMotionAvailable || (useSimulation && isSimulationAvailable)) }

    private var isWorkoutDenied = false
    @ObservationIgnored private var machine = SessionMachine()
    @ObservationIgnored private var preferences: WatchPreferences
    @ObservationIgnored private var commands = CommandQueue()
    @ObservationIgnored private let recorder = MotionRecorder()
    @ObservationIgnored private let workout = WorkoutService()
    @ObservationIgnored private let engine = RecordingEngine()
    @ObservationIgnored private let link: PhoneLink
    @ObservationIgnored private let outbox: Outbox
    @ObservationIgnored private let pendingUpdates: AsyncStream<Int>
    @ObservationIgnored private var simulated: (any MotionSource)?
    /// Latest start, pause or resume.
    @ObservationIgnored private var phaseChanged = Date()
    /// Latest swing result or reminder from the iPhone, which also means that practice goes on.
    @ObservationIgnored private var lastWord = Date.distantPast
    @ObservationIgnored private var isDraining = false
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var remoteLaunchTimeout: Task<Void, Never>?
    @ObservationIgnored private var commandRetry: Task<Void, Never>?
    @ObservationIgnored private var effectChain: Task<Void, Never>?
    @ObservationIgnored private var isLaunched = false
    @ObservationIgnored private let stateFile: URL

    private static let preferencesKey = "watchPreferences"
    private static let motionDenied = "Motion access is off. Turn it on in Settings › Privacy & Security › Motion & Fitness."
    private static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private static let clockKey = "motionClockIsContinuous"

    private init() {
        let defaults = UserDefaults.standard
        let preferences = defaults.data(forKey: Self.preferencesKey)
            .flatMap { try? JSONDecoder().decode(WatchPreferences.self, from: $0) } ?? WatchPreferences()
        self.preferences = preferences
        club = preferences.lastClub
        isMotionAvailable = recorder.isAvailable
        isSimulationAvailable = SimulatedSensors.makeSources().contains { $0.source == .watch }

        let link = PhoneLink(clock: defaults.bool(forKey: Self.clockKey) ? .continuous : .uptime)
        self.link = link
        let support = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        stateFile = support.appending(path: "active-session.json")
        let (updates, continuation) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        pendingUpdates = updates
        outbox = Outbox(directory: support.appending(path: "Outbox", directoryHint: .isDirectory),
                        transport: link) { continuation.yield($0) }
    }

    // MARK: Launch

    func launch() {
        guard !isLaunched else { return }
        isLaunched = true
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        workout.onLost = { [weak self] in self?.workoutLost() }
        workout.onPauseToggleRequest = { [weak self] in self?.togglePause() }
        recorder.onStall = { [weak self] in self?.isMotionMissing = true }
        isWorkoutDenied = workout.isDenied
        observe()
        link.activate()
        Task {
            // Crash recovery is announced shortly after launch; give it precedence over cleanup.
            try? await Task.sleep(for: .seconds(3))
            if phase == .idle { clearState() }
            await outbox.recoverLeftovers(excluding: machine.config?.sessionID)
        }
    }

    private func observe() {
        Task { [weak self, events = link.events] in for await event in events { self?.handle(event) } }
        Task { [weak self, events = engine.events] in for await event in events { self?.handle(event) } }
        Task { [weak self, pendingUpdates] in for await count in pendingUpdates { self?.pendingCount = count } }
    }

    func requestPermissions() async {
        guard isMotionAvailable else { return }
        await workout.requestPermission()
        isWorkoutDenied = workout.isDenied
        await attachWorkout()
    }

    /// Permission can arrive while a session is already recording.
    private func attachWorkout() async {
        guard [.starting, .recording, .paused].contains(phase), !isSimulatedSession, recordsOnlyWhileAwake, let id = machine.config?.sessionID,
              await workout.start(at: Date()) else { return }
        // Starting takes a moment; the session may be over by now.
        guard machine.config?.sessionID == id, phase != .stopping else {
            if phase == .idle { await workout.end(save: false) }
            return
        }
        recordsOnlyWhileAwake = false
        if phase == .paused { workout.pause() } else { recorder.switchToBatched() }
    }

    /// Called when the app becomes active, since access can change in Settings.
    func refreshPermissions() { isWorkoutDenied = workout.isDenied }

    /// The iPhone opened this app through HealthKit. The workout keeps the app running until the start command arrives.
    func launchedByPhone() {
        launch()
        guard phase == .idle, isMotionAvailable else { return }
        remoteLaunchTimeout?.cancel()
        remoteLaunchTimeout = Task {
            _ = await workout.start(at: Date())
            sendStatus()
            try? await Task.sleep(for: .seconds(SessionPolicy.remoteLaunchGrace))
            guard !Task.isCancelled, phase == .idle else { return }
            await workout.end(save: false)
        }
    }

    /// Continues a session after the app was terminated while its workout was running.
    func recoverSession() {
        launch()
        let stored = (try? Data(contentsOf: stateFile)).flatMap { try? JSONDecoder().decode(ActiveSessionState.self, from: $0) }
        Task {
            guard await workout.recover() else { return }
            guard let stored, phase == .idle else {
                if phase == .idle { await workout.end(save: false) }
                return
            }
            timer = ActiveTimer(accumulated: stored.activeDuration)
            tally = SwingTally(count: stored.swingCount)
            isSimulatedSession = false
            dispatch(.recovered(stored.config, stored.isLocalOrigin ? .local : .remote, paused: stored.isPaused))
            do { try await outbox.open(stored.config) } catch { alertMessage = error.localizedDescription }
            await outbox.resume(stored.config.sessionID)
            await engine.begin(stored.config, firstSequence: stored.reservedSequence, outbox: outbox)
            startHeartbeat()
            if phase == .recording {
                timer.run(at: Date())
                startSensors()
            }
        }
    }

    // MARK: User actions

    func start() {
        guard canStart else { return }
        if MotionRecorder.isDenied, !useSimulation {
            alertMessage = Self.motionDenied
            return
        }
        dispatch(.start(preferences.makeConfig(club: club, date: Date()), .local))
    }

    func stop() { dispatch(.stop(nil, .local)) }

    /// Marks a swing that was not counted, for judging and tuning detection later.
    func markMissedSwing() {
        guard phase == .recording, let id = machine.linkSessionID else { return }
        lastWord = Date()
        if !isSimulatedSession { send(.missedSwing(id, watchTime: link.motionTime)) }
        play(.click)
    }

    func togglePause() {
        dispatch(phase == .paused ? .resume(nil, .local) : .pause(nil, .local))
    }

    // MARK: Events

    private func handle(_ event: LinkEvent) {
        switch event {
        case .activated:
            sendStatus()
        case .reachability(let reachable):
            isPhoneReachable = reachable
            guard reachable else { return }
            sendQueuedCommands()
            sendStatus()
            Task { await outbox.connectionRestored() }
        case .context(let config):
            adopt(config)
        case .transferFinished(let name, let succeeded):
            Task { await outbox.transferFinished(fileName: name, succeeded: succeeded) }
        case .message(let message):
            switch message {
            case .start(let config):
                guard isMotionAvailable, !MotionRecorder.isDenied else {
                    if isMotionAvailable { alertMessage = Self.motionDenied }
                    sendStatus() // idle: tells the iPhone that this watch did not join
                    return
                }
                adopt(config)
                dispatch(.start(config, .remote))
            case .pause(let id): dispatch(.pause(id, .remote))
            case .resume(let id): dispatch(.resume(id, .remote))
            case .stop(let id): dispatch(.stop(id, .remote))
            case .club(let id, let club): dispatch(.changeClub(id, club))
            case .swing(let summary):
                guard !isSimulatedSession, !isCalibrating, phase != .idle else { return }
                lastWord = Date()
                let isNews = tally.received(summary, isCaughtUp: pendingCount <= 2, at: Date())
                if isNews { playSwingHaptic(onTarget: summary.isOnTarget) }
            case .status, .clockPing, .clockPong, .missedSwing: break
            }
        }
    }

    private func handle(_ event: EngineEvent) {
        switch event {
        case .swing(let swing):
            guard phase == .recording, let config else { return }
            let tempo = swing.timeline.tempoRatio
            let onTarget = tempo.map(config.isOnTarget)
            if tally.detectedLocally(tempo: tempo, isOnTarget: onTarget, at: Date()) { playSwingHaptic(onTarget: onTarget) }
        case .rate(let rate):
            sampleRate = rate
            isMotionMissing = false
        case .clock(let clock):
            guard !isSimulatedSession else { return }
            link.setClock(clock)
            UserDefaults.standard.set(clock == .continuous, forKey: Self.clockKey)
        case .storageFailed(let message):
            alertMessage = "Motion could not be saved on this watch. \(message)"
        }
    }

    private func dispatch(_ event: SessionMachine.Event) {
        let effects = machine.handle(event)
        phase = machine.phase
        config = machine.config ?? config
        guard !effects.isEmpty else { return }
        // Effects run strictly in order, even while a slow one (permission prompt, delivery) is in progress.
        let previous = effectChain
        effectChain = Task {
            await previous?.value
            for effect in effects { await run(effect) }
        }
    }

    private func run(_ effect: SessionMachine.Effect) async {
        switch effect {
        case .begin(let config): await begin(config)
        case .pauseRecording: await pauseRecording()
        case .resumeRecording: resumeRecording()
        case .finish: await finish()
        case .changeClub(let config):
            club = config.club
            await engine.changeClub(config)
            await saveState()
        case .send(let message):
            // Do not announce a session whose sensors failed to start.
            if case .start(let config) = message, machine.config?.sessionID != config.sessionID { return }
            if !isSimulatedSession { send(message) }
        case .sendStatus:
            pendingCount = await outbox.pendingCount
            sendStatus()
        }
    }

    // MARK: Recording

    private func begin(_ config: WatchSessionConfig) async {
        remoteLaunchTimeout?.cancel()
        remoteLaunchTimeout = nil
        // The iPhone always wants real motion.
        isSimulatedSession = useSimulation && isSimulationAvailable && machine.origin == .local
        if !config.isCalibration { club = config.club }
        tally = SwingTally()
        timer = ActiveTimer()
        sampleRate = nil
        recordsOnlyWhileAwake = false
        isMotionMissing = false
        if isSimulatedSession {
            await engine.begin(config, firstSequence: 0, outbox: nil)
            guard await startSimulation(config) else {
                alertMessage = "Simulated motion could not start."
                dispatch(.didFail)
                return
            }
        } else {
            // An unanswered permission request must not hold up recording; the workout joins once it is allowed.
            recordsOnlyWhileAwake = !(await workout.start(at: Date()))
            if workout.needsPermission { Task { await requestPermissions() } }
            do { try await outbox.open(config) } catch {
                alertMessage = "This watch cannot store the recording. \(error.localizedDescription)"
                await workout.end(save: false)
                dispatch(.didFail)
                return
            }
            await engine.begin(config, firstSequence: 0, outbox: outbox)
            startSensors()
        }
        timer.run(at: Date())
        startHeartbeat()
        play(.start)
        dispatch(.didStart)
        await saveState()
    }

    private func startSensors() {
        let stream = recorder.start(hasActiveWorkout: workout.isActive)
        consumer = Task { [engine] in for await delivery in stream { await engine.ingest(delivery) } }
    }

    private func startSimulation(_ config: WatchSessionConfig) async -> Bool {
        guard let source = SimulatedSensors.makeSources().first(where: { $0.source == .watch }) else { return false }
        let stream = source.batches()
        do { try await source.start(config) } catch { return false }
        simulated = source
        consumer = Task { [engine] in
            for await batch in stream {
                guard !Task.isCancelled else { return }
                await engine.ingest(batch.samples)
            }
        }
        return true
    }

    private func pauseRecording() async {
        isDraining = true
        defer { isDraining = false }
        timer.pause(at: Date())
        phaseChanged = Date()
        isMotionMissing = false
        if let simulated {
            await simulated.pause()
        } else {
            await recorder.waitForPendingMotion()
            recorder.stop()
            await consumer?.value // the stream ends with stop(); let it drain
            workout.pause()
        }
        await engine.flush()
        await waitForDelivery()
        sampleRate = nil
        play(.stop)
        await saveState()
    }

    /// Gives the iPhone, which is waiting to pause, a moment to receive the last batches.
    private func waitForDelivery() async {
        guard !isSimulatedSession else { return }
        let deadline = Date().addingTimeInterval(1)
        while isPhoneReachable, Date() < deadline, await outbox.pendingCount > 0 {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func resumeRecording() {
        phaseChanged = Date()
        timer.run(at: Date())
        if let simulated {
            Task { await simulated.resume() }
        } else {
            workout.resume()
            startSensors()
        }
        play(.start)
        Task { await saveState() }
    }

    private func finish() async {
        heartbeat?.cancel()
        heartbeat = nil
        timer.pause(at: Date())
        if let simulated {
            await simulated.stop()
            consumer?.cancel()
            self.simulated = nil
        } else {
            await recorder.waitForPendingMotion()
            recorder.stop()
            await consumer?.value
        }
        consumer = nil
        await engine.end()
        if !isSimulatedSession, let config = machine.config {
            // The workout is still running here, which keeps the app awake for the last deliveries.
            await outbox.close(config.sessionID, keepUndelivered: !config.isCalibration)
            // The iPhone waits briefly for this before it closes the session; saving a workout can take longer.
            pendingCount = await outbox.pendingCount
            sendStatus()
            await workout.end(save: config.saveWorkout && !config.isCalibration)
        }
        clearState()
        sampleRate = nil
        isMotionMissing = false
        recordsOnlyWhileAwake = false
        play(.stop)
        dispatch(.didStop)
    }

    private func workoutLost() {
        guard phase == .recording || phase == .paused || phase == .starting else { return }
        recordsOnlyWhileAwake = true
        recorder.switchToFallback()
    }

    private func startHeartbeat() {
        phaseChanged = Date()
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self else { return }
                await self.saveState()
                // The iPhone takes a paused status as "everything is delivered".
                if !self.isDraining { self.sendStatus() }
                let lastActivity = max(self.tally.lastSwing ?? .distantPast, self.phaseChanged, self.lastWord)
                if SessionPolicy.shouldStop(self.phase, lastActivity: lastActivity, now: Date()) {
                    self.dispatch(.stop(nil, .local))
                }
            }
        }
    }

    // MARK: Persistence

    private func saveState() async {
        guard !isSimulatedSession, let config = machine.config, !config.isCalibration else { return }
        // Batches written after this point still get unique numbers after a crash.
        let state = ActiveSessionState(config: config, isLocalOrigin: machine.origin == .local,
                                       reservedSequence: await engine.nextSequence + 200, isPaused: phase == .paused,
                                       activeDuration: timer.elapsed(at: Date()), swingCount: tally.count)
        guard phase == .recording || phase == .paused else { return }
        try? JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    private func clearState() { try? FileManager.default.removeItem(at: stateFile) }

    private func adopt(_ config: WatchSessionConfig) {
        preferences.adopt(config)
        if phase == .idle, !config.isCalibration { club = config.club }
        savePreferences()
    }

    private func savePreferredClub() {
        preferences.lastClub = club
        savePreferences()
    }

    private func savePreferences() {
        UserDefaults.standard.set(try? JSONEncoder().encode(preferences), forKey: Self.preferencesKey)
    }

    // MARK: Link

    private func send(_ message: LinkMessage) {
        link.send(message) { [weak self] in
            Task { @MainActor in self?.keepForLater(message) }
        }
    }

    private func sendQueuedCommands() { for command in commands.drain() { send(command) } }

    /// A message can fail while the iPhone still counts as reachable, and then no reachability change follows.
    private func keepForLater(_ message: LinkMessage) {
        commands.add(message)
        guard commandRetry == nil, !commands.commands.isEmpty else { return }
        commandRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(SessionPolicy.commandRetryDelay))
            guard let self else { return }
            self.commandRetry = nil
            if self.link.isReachable { self.sendQueuedCommands() }
        }
    }

    private func sendStatus() {
        // A simulated session is private to the watch.
        let battery = WKInterfaceDevice.current().batteryLevel
        link.send(.status(WatchStatus(
            phase: isSimulatedSession ? .idle : machine.linkPhase, sessionID: isSimulatedSession ? nil : machine.linkSessionID,
            sampleRate: sampleRate ?? 0, batteryLevel: battery >= 0 ? Double(battery) : nil,
            pendingBatches: pendingCount, club: isSimulatedSession ? nil : machine.config?.club,
            appVersion: Self.appVersion)))
    }

    // MARK: Haptics

    /// Three patterns that feel different without looking: a single tap, a rising one and a falling one.
    private func playSwingHaptic(onTarget: Bool?) {
        switch SwingVerdict(isOnTarget: onTarget) {
        case .counted: play(.click)
        case .onTarget: play(.success)
        case .offTarget: play(.directionDown)
        }
    }

    private func play(_ haptic: WKHapticType) {
        guard config?.hapticsEnabled ?? true else { return }
        WKInterfaceDevice.current().play(haptic)
    }
}
