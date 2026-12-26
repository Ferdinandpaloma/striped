import Foundation
import SwingCore

/// Session lifecycle as a pure reducer: events in, effects out.
///
/// Echo rule: only actions that originate on this watch produce a command for the iPhone. Commands received
/// from the iPhone produce a status update at most, so the two sides cannot bounce commands.
struct SessionMachine: Sendable {
    enum Phase: Sendable, Equatable { case idle, starting, recording, paused, stopping }
    enum Origin: Sendable { case local, remote }

    enum Event: Sendable {
        case start(WatchSessionConfig, Origin)
        case pause(UUID?, Origin)
        case resume(UUID?, Origin)
        case stop(UUID?, Origin)
        /// From the iPhone, mid-session.
        case changeClub(UUID, Club)
        /// Sensors are running.
        case didStart
        case didFail
        /// Everything recorded has been handed to the outbox.
        case didStop
        /// Reattached to a session that survived an app crash.
        case recovered(WatchSessionConfig, Origin, paused: Bool)
    }

    enum Effect: Sendable, Equatable {
        case begin(WatchSessionConfig)
        case pauseRecording
        case resumeRecording
        case changeClub(WatchSessionConfig)
        case finish
        case send(LinkMessage)
        case sendStatus
    }

    private(set) var phase: Phase = .idle
    private(set) var config: WatchSessionConfig?
    private(set) var origin: Origin = .local
    /// A session that takes over once the current one has stopped.
    private var queued: (config: WatchSessionConfig, origin: Origin)?
    private var stopRequested = false
    /// Recently ended sessions; a late or repeated start for one of these is ignored.
    private var ended: [UUID] = []
    /// Those that never started here because the sensors failed.
    private var failed: Set<UUID> = []

    var linkPhase: WatchStatus.Phase {
        switch phase {
        case .idle, .stopping: .idle
        case .starting, .recording: .recording
        case .paused: .paused
        }
    }

    /// Session to name in a status. When idle it is the last one that ended, which tells the iPhone that it is over
    /// rather than never started; nil after a relaunch.
    var linkSessionID: UUID? { config?.sessionID ?? ended.last }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .start(let config, let origin): return start(config, origin)

        case .didStart:
            guard phase == .starting else { return [] }
            phase = .recording
            if stopRequested { return stop(notifying: false) }
            return [.sendStatus]

        case .didFail:
            guard phase == .starting, let config else { return [] }
            let notify = origin == .local
            failed.insert(config.sessionID)
            return (notify ? [.send(.stop(config.sessionID))] : []) + complete()

        case .pause(let id, let origin):
            guard phase == .recording, matches(id), let config else { return [] }
            phase = .paused
            return [.pauseRecording] + (origin == .local ? [.send(.pause(config.sessionID))] : []) + [.sendStatus]

        case .resume(let id, let origin):
            guard phase == .paused, matches(id), let config else { return [] }
            phase = .recording
            return [.resumeRecording] + (origin == .local ? [.send(.resume(config.sessionID))] : []) + [.sendStatus]

        case .changeClub(let id, let club):
            if let next = queued, next.config.sessionID == id {
                queued = (next.config.with(club: club), next.origin)
                return []
            }
            guard let config, config.sessionID == id, phase != .stopping else { return [] }
            // Always answer: the iPhone repeats the change until a status shows it.
            guard config.club != club else { return [.sendStatus] }
            let changed = config.with(club: club)
            self.config = changed
            return [.changeClub(changed), .sendStatus]

        case .stop(let id, let origin):
            if let id, id == queued?.config.sessionID { queued = nil; remember(id); return [] }
            guard matches(id) else { return [] }
            switch phase {
            case .recording, .paused: return stop(notifying: origin == .local)
            case .starting:
                stopRequested = true
                return origin == .local ? config.map { [.send(.stop($0.sessionID))] } ?? [] : []
            case .idle, .stopping: return []
            }

        case .didStop:
            guard phase == .stopping else { return [] }
            return complete()

        case .recovered(let config, let origin, let paused):
            guard phase == .idle else { return [] }
            self.config = config
            self.origin = origin
            phase = paused ? .paused : .recording
            return [.sendStatus]
        }
    }

    private func matches(_ id: UUID?) -> Bool { config != nil && (id == nil || id == config?.sessionID) }

    private mutating func remember(_ id: UUID) {
        ended.append(id)
        if ended.count > 20 { ended.removeFirst() }
    }

    private mutating func start(_ config: WatchSessionConfig, _ origin: Origin) -> [Effect] {
        // The iPhone repeats a start until it sees a status, so answer instead of starting again.
        guard config.sessionID != self.config?.sessionID else { return origin == .remote ? [.sendStatus] : [] }
        guard !ended.contains(config.sessionID) else {
            guard origin == .remote else { return [] }
            // The iPhone still believes in a session that is over, for example because this watch's start reached it
            // late. One that only failed here may go on without the watch.
            return failed.contains(config.sessionID) ? [.sendStatus] : [.send(.stop(config.sessionID)), .sendStatus]
        }
        guard phase == .idle else {
            // The iPhone only starts a session it has already adopted, so its session wins.
            guard origin == .remote else { return [] }
            queued = (config, origin)
            switch phase {
            case .recording, .paused: return stop(notifying: false)
            case .starting: stopRequested = true
            case .idle, .stopping: break
            }
            return []
        }
        self.config = config
        self.origin = origin
        stopRequested = false
        phase = .starting
        return [.begin(config)] + (origin == .local ? [.send(.start(config))] : [])
    }

    private mutating func stop(notifying: Bool) -> [Effect] {
        guard let config else { return [] }
        phase = .stopping
        return [.finish] + (notifying ? [.send(.stop(config.sessionID))] : [])
    }

    private mutating func complete() -> [Effect] {
        if let id = config?.sessionID { remember(id) }
        phase = .idle
        config = nil
        stopRequested = false
        if let next = queued {
            queued = nil
            return start(next.config, next.origin)
        }
        return [.sendStatus]
    }
}

enum SessionPolicy {
    /// A forgotten session ends itself after this long without a swing, protecting the battery.
    static let autoStopInterval: TimeInterval = 20 * 60
    /// A paused session keeps its workout running, so a forgotten pause ends too.
    static let pausedStopInterval: TimeInterval = 60 * 60
    /// After the iPhone launches this app, how long to hold the workout open for its start command.
    static let remoteLaunchGrace: TimeInterval = 20
    /// Wait before repeating a command that failed although the iPhone looked reachable.
    static let commandRetryDelay: TimeInterval = 3

    /// `lastActivity` is the latest swing, start, pause or resume.
    static func shouldStop(_ phase: SessionMachine.Phase, lastActivity: Date, now: Date) -> Bool {
        switch phase {
        case .recording: now.timeIntervalSince(lastActivity) > autoStopInterval
        case .paused: now.timeIntervalSince(lastActivity) > pausedStopInterval
        case .idle, .starting, .stopping: false
        }
    }
}

/// Golfer preferences last received from the iPhone, used for sessions started on the wrist.
struct WatchPreferences: Codable, Sendable, Equatable {
    var latest: WatchSessionConfig?
    var targets: [Club: SwingTargets] = [:]
    var lastClub: Club = .iron

    /// Calibrations use a fixed club and never save a workout, so they say nothing about preferences.
    mutating func adopt(_ config: WatchSessionConfig) {
        guard !config.isCalibration else { return }
        latest = config
        targets = config.clubTargets
        targets[config.club] = config.targets
        lastClub = config.club
    }

    func settings(for club: Club) -> UserSettings {
        var settings = UserSettings()
        settings.targets = targets
        if let latest {
            settings.handedness = latest.handedness
            settings.watchWrist = latest.watchWrist
            settings.watchCrown = latest.watchCrown
            settings.detectionSensitivity = latest.detectionSensitivity
            settings.audio.hapticsEnabled = latest.hapticsEnabled
            settings.saveWorkouts = latest.saveWorkout
            settings.detectorTuning = latest.detectorTuning ?? [:]
        }
        return settings
    }

    func makeConfig(club: Club, date: Date, id: UUID = UUID()) -> WatchSessionConfig {
        var config = WatchSessionConfig(sessionID: id, startDate: date, club: club, settings: settings(for: club))
        config.goalTitle = latest?.goalTitle
        return config
    }
}

extension WatchSessionConfig {
    /// Settings equivalent to this config, for building a detector.
    var detectorSettings: UserSettings {
        var preferences = WatchPreferences()
        preferences.adopt(self)
        return preferences.settings(for: club)
    }

    func isOnTarget(_ tempo: Double) -> Bool { abs(tempo - targets.tempoRatio) <= targets.tempoTolerance }
}

/// Everything needed to continue a session after the app was terminated mid-workout.
struct ActiveSessionState: Codable, Sendable, Equatable {
    var config: WatchSessionConfig
    var isLocalOrigin: Bool
    /// Upper bound of the sequence numbers already used.
    var reservedSequence: Int
    var isPaused: Bool
    var activeDuration: TimeInterval
    var swingCount: Int
}

/// Active time, excluding pauses.
struct ActiveTimer: Sendable, Equatable {
    private(set) var accumulated: TimeInterval = 0
    private(set) var runningSince: Date?

    init(accumulated: TimeInterval = 0) { self.accumulated = accumulated }
    mutating func run(at date: Date) { if runningSince == nil { runningSince = date } }
    mutating func pause(at date: Date) { accumulated = elapsed(at: date); runningSince = nil }
    func elapsed(at date: Date) -> TimeInterval {
        accumulated + (runningSince.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }
}

/// Merges the watch's instant swing preview with the iPhone's authoritative results.
struct SwingTally: Sendable, Equatable {
    /// A local detection and an iPhone result closer than this belong to the same swing.
    static let matchWindow: TimeInterval = 10

    private(set) var confirmed: Int
    private(set) var tempo: Double?
    private(set) var isOnTarget: Bool?
    /// Shape of the latest swing. Only the iPhone works it out, so it is nil until its result arrives.
    private(set) var path: PathSketch?
    /// Progress as the iPhone last reported it.
    private(set) var goal: GoalProgress?
    private(set) var lastSwing: Date?
    /// Local detections the iPhone has not reported yet.
    private var unconfirmed: [Date] = []
    /// iPhone results that arrived before the local detection.
    private var early: [Date] = []

    init(count: Int = 0) { confirmed = count }

    var count: Int { confirmed + unconfirmed.count }

    /// Returns true when this is news to the golfer and deserves a haptic.
    mutating func detectedLocally(tempo: Double?, isOnTarget: Bool?, at now: Date) -> Bool {
        early.removeAll { now.timeIntervalSince($0) > Self.matchWindow }
        if !early.isEmpty {
            early.removeFirst()
            return false
        }
        unconfirmed.append(now)
        self.tempo = tempo
        self.isOnTarget = isOnTarget
        path = nil
        lastSwing = now
        return true
    }

    /// `isCaughtUp` is false while recorded data is still on its way to the iPhone; until then,
    /// unreported local swings are pending rather than rejected.
    mutating func received(_ summary: SwingSummary, isCaughtUp: Bool, at now: Date) -> Bool {
        let new = max(0, summary.count - confirmed)
        confirmed = summary.count
        let matched = min(new, unconfirmed.count)
        unconfirmed.removeFirst(matched)
        if isCaughtUp { unconfirmed.removeAll { now.timeIntervalSince($0) > Self.matchWindow } }
        // Older backlog results must not replace the tempo of a newer local swing.
        if unconfirmed.isEmpty {
            tempo = summary.tempoRatio
            isOnTarget = summary.isOnTarget
            path = summary.path
        }
        goal = summary.goal
        guard new > matched else { return false }
        early.append(contentsOf: repeatElement(now, count: new - matched))
        lastSwing = now
        return true
    }
}

/// How a swing went, for haptics and symbols.
enum SwingVerdict: Sendable, Equatable {
    /// Without a tempo there is nothing to judge.
    case counted, onTarget, offTarget
    init(isOnTarget: Bool?) { self = isOnTarget.map { $0 ? .onTarget : .offTarget } ?? .counted }
}

/// The one thing the golfer should know about the recording or the link, most important first.
enum WatchNotice: Sendable, Equatable {
    case motionDenied, noMotion
    /// No workout permission: recording pauses whenever the wrist drops.
    case wristMustStayRaised
    case savingOnWatch
    case sending(Int)

    /// One or two batches are always in transit while recording.
    static let batchesInTransit = 2

    init?(isRecording: Bool, isMotionDenied: Bool, isMotionMissing: Bool, recordsOnlyWhileAwake: Bool,
          isPhoneReachable: Bool, pendingCount: Int) {
        if isMotionDenied { self = .motionDenied }
        else if isRecording, isMotionMissing { self = .noMotion }
        else if recordsOnlyWhileAwake { self = .wristMustStayRaised }
        else if isRecording, !isPhoneReachable { self = .savingOnWatch }
        else if pendingCount > (isRecording ? Self.batchesInTransit : 0) { self = .sending(pendingCount) }
        else { return nil }
    }
}
