import Foundation
import SwingCore

/// Keeps the iPhone and watch agreed on the current session without echoing each other's commands.
///
/// `desired` is what the iPhone wants, `watch` what the watch last showed. Commands are sent only when
/// the two differ and are repeated with backoff until the watch confirms.
struct WatchSessionCoordinator: Sendable {
    typealias Phase = WatchStatus.Phase

    enum Event: Sendable, Equatable {
        case start(WatchSessionConfig), pause(UUID), resume(UUID), stop(UUID)
    }

    struct Desired: Sendable, Equatable { var config: WatchSessionConfig; var phase: Phase }
    struct Observed: Sendable, Equatable { var sessionID: UUID; var phase: Phase }

    private(set) var desired: Desired?
    private(set) var watch: Observed?
    /// The watch has taken part in the desired session at least once.
    private(set) var isConfirmed = false
    /// Club from the newest status of the desired session; nil until one names it.
    private var watchClub: Club?
    private var pendingStop: UUID?
    /// Sessions that ended here. A watch that missed this, for example while out of reach, is told again.
    private var ended: [UUID] = []
    private var lastSend: TimeInterval?
    private var attempts = 0
    private let backoff = ReconnectionMachine(configuration: {
        var c = ReconnectionMachine.Configuration()
        c.initialDelay = 3
        return c
    }())

    // MARK: Local commands

    mutating func start(_ config: WatchSessionConfig, now: TimeInterval) -> [LinkMessage] {
        desired = Desired(config: config, phase: .recording)
        pendingStop = nil
        watchClub = nil
        isConfirmed = watch?.sessionID == config.sessionID && watch?.phase != .idle
        ended.removeAll { $0 == config.sessionID }
        return isConfirmed ? [] : send([.start(config)], now: now)
    }

    mutating func setPhase(_ phase: Phase, now: TimeInterval) -> [LinkMessage] {
        guard let id = desired?.config.sessionID else { return [] }
        desired?.phase = phase
        guard isConfirmed, watch?.phase != phase else { return [] }
        return send([phase == .paused ? .pause(id) : .resume(id)], now: now)
    }

    mutating func changeClub(_ club: Club, now: TimeInterval) -> [LinkMessage] {
        guard let config = desired?.config, config.club != club else { return [] }
        desired?.config = config.with(club: club)
        // An unconfirmed watch gets the new club with its start command.
        return isConfirmed ? send([.club(config.sessionID, club)], now: now) : []
    }

    mutating func stop(now: TimeInterval) -> [LinkMessage] {
        guard let id = desired?.config.sessionID else { return [] }
        desired = nil
        isConfirmed = false
        // Ending practice here ends it on the wrist too, even when the watch had not switched to this session yet.
        let other = watch.flatMap { $0.phase != .idle && $0.sessionID != id ? $0.sessionID : nil }
        ended += [id] + (other.map { [$0] } ?? [])
        ended.removeFirst(max(0, ended.count - 20))
        // Also when the watch last showed another session: it may be about to join this one.
        guard watch != Observed(sessionID: id, phase: .idle) else { return [] }
        pendingStop = id
        return send([.stop(id)] + (other.map { [.stop($0)] } ?? []), now: now)
    }

    /// Commands still unconfirmed. Call on reachability changes and periodically while reachable.
    mutating func reconcile(now: TimeInterval, force: Bool = false) -> [LinkMessage] {
        if !force, let lastSend, now - lastSend < backoff.delay(beforeAttempt: attempts) { return [] }
        if desired == nil, let missedStop {
            attempts += 1; lastSend = now
            return [.stop(missedStop)]
        }
        if let pendingStop {
            // Without confirmation a stop is repeated a few times, not forever.
            if attempts > 5 { self.pendingStop = nil; return [] }
            attempts += 1; lastSend = now
            return [.stop(pendingStop)]
        }
        guard let desired else { return [] }
        let id = desired.config.sessionID
        guard let watch, watch.sessionID == id else {
            // Also when the golfer started another session on the wrist while out of reach: practice goes on in one
            // session, and what the watch recorded before is imported as its own.
            attempts += 1; lastSend = now
            return [.start(desired.config)]
        }
        guard watch.phase != desired.phase else {
            guard let watchClub, watchClub != desired.config.club else { return [] }
            attempts += 1; lastSend = now
            return [.club(id, desired.config.club)]
        }
        attempts += 1; lastSend = now
        return [desired.phase == .paused ? .pause(id) : .resume(id)]
    }

    private mutating func send(_ messages: [LinkMessage], now: TimeInterval) -> [LinkMessage] {
        attempts = 1; lastSend = now
        return messages
    }

    /// The golfer switched to another watch, which knows nothing about this session.
    mutating func watchChanged() {
        watch = nil
        watchClub = nil
        isConfirmed = false
        pendingStop = nil
        lastSend = nil
    }

    /// Something still has to be confirmed by the watch.
    var hasPendingCommand: Bool { pendingStop != nil || (desired == nil && missedStop != nil) }

    /// A session the watch is still running although it ended here.
    private var missedStop: UUID? { watch.flatMap { $0.phase != .idle && ended.contains($0.sessionID) ? $0.sessionID : nil } }

    /// The watch is running a session this iPhone does not have.
    var isWatchRecordingAlone: Bool { desired == nil && !hasPendingCommand && watch.map { $0.phase != .idle } ?? false }

    // MARK: From the watch

    mutating func receive(_ message: LinkMessage) -> Event? {
        switch message {
        case .start(let config):
            watch = Observed(sessionID: config.sessionID, phase: .recording)
            guard desired?.config.sessionID != config.sessionID else { isConfirmed = true; return nil }
            // A start that was held up must not bring back a session that has ended here since.
            return desired == nil && !ended.contains(config.sessionID) ? .start(config) : nil
        case .pause(let id):
            return observe(id, .paused, wants: .recording) ? .pause(id) : nil
        case .resume(let id):
            return observe(id, .recording, wants: .paused) ? .resume(id) : nil
        case .stop(let id):
            if pendingStop == id { pendingStop = nil }
            if watch?.sessionID == id || watch == nil { watch = Observed(sessionID: id, phase: .idle) }
            return desired?.config.sessionID == id ? .stop(id) : nil
        case .status(let status):
            return receive(status)
        case .club, .clockPing, .clockPong, .swing, .missedSwing:
            return nil
        }
    }

    private mutating func observe(_ id: UUID, _ phase: Phase, wants current: Phase) -> Bool {
        watch = Observed(sessionID: id, phase: phase)
        guard let desired, desired.config.sessionID == id else { return false }
        isConfirmed = true
        return desired.phase == current
    }

    private mutating func receive(_ status: WatchStatus) -> Event? {
        guard let id = status.sessionID else {
            // Idle with no session: never started, or the watch app relaunched. `reconcile` restarts it.
            if status.phase == .idle { watch = nil; pendingStop = nil }
            return nil
        }
        watch = Observed(sessionID: id, phase: status.phase)
        if pendingStop == id, status.phase == .idle { pendingStop = nil }
        guard desired?.config.sessionID == id else { return nil }
        if let club = status.club { watchClub = club }
        if status.phase == .idle {
            // Its stop message was lost. An idle report before confirmation is just stale.
            return isConfirmed ? .stop(id) : nil
        }
        isConfirmed = true
        return nil
    }

    /// Motion data proves the watch is recording this session.
    mutating func receivedBatch(sessionID: UUID) {
        guard desired?.config.sessionID == sessionID, !isConfirmed else { return }
        isConfirmed = true
        watch = Observed(sessionID: sessionID, phase: .recording)
    }
}
