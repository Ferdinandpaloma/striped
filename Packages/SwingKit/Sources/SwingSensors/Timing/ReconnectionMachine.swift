import Foundation

/// Decides when to retry a lost connection. Holds no timers: the owner calls `poll` and performs attempts.
public struct ReconnectionMachine: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case idle
        case connected
        /// Next attempt is due at this monotonic time.
        case waiting(attempt: Int, until: TimeInterval)
        case attempting(attempt: Int, since: TimeInterval)
        case gaveUp
    }

    public struct Configuration: Sendable, Equatable {
        public var initialDelay: TimeInterval = 0.5
        public var multiplier = 2.0
        public var maximumDelay: TimeInterval = 15
        /// An attempt without an outcome after this long counts as failed.
        public var attemptTimeout: TimeInterval = 8
        /// nil keeps trying for as long as the session lasts.
        public var maximumAttempts: Int?
        public init() {}
    }

    public let configuration: Configuration
    public private(set) var state: State = .idle

    public init(configuration: Configuration = .init()) { self.configuration = configuration }

    public func delay(beforeAttempt attempt: Int) -> TimeInterval {
        min(configuration.maximumDelay, configuration.initialDelay * pow(configuration.multiplier, Double(max(0, attempt - 1))))
    }

    public var isRecovering: Bool {
        switch state {
        case .waiting, .attempting: true
        default: false
        }
    }

    public mutating func connected() { state = .connected }
    public mutating func stop() { state = .idle }

    /// Starts recovery. Ignored while already recovering.
    public mutating func lost(now: TimeInterval) {
        guard !isRecovering else { return }
        schedule(1, now: now)
    }

    public mutating func attemptFailed(now: TimeInterval) {
        guard case .attempting(let attempt, _) = state else { return }
        schedule(attempt + 1, now: now)
    }

    /// True exactly when the owner should start an attempt now.
    public mutating func poll(now: TimeInterval) -> Bool {
        if case .attempting(_, let since) = state, now - since >= configuration.attemptTimeout { attemptFailed(now: now) }
        guard case .waiting(let attempt, let until) = state, now >= until else { return false }
        state = .attempting(attempt: attempt, since: now)
        return true
    }

    private mutating func schedule(_ attempt: Int, now: TimeInterval) {
        if let limit = configuration.maximumAttempts, attempt > limit { state = .gaveUp; return }
        state = .waiting(attempt: attempt, until: now + delay(beforeAttempt: attempt))
    }
}
