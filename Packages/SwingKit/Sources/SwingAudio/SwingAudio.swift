import Foundation
import Observation
import SwingCore

@MainActor
public final class FeedbackEngine: FeedbackDelivering {
    public init() {}
    public func swingCompleted(_ swing: SwingRecord, settings: UserSettings) {}
    public func sessionStarted(settings: UserSettings) {}
    public func sessionStopped() {}
}

@MainActor @Observable
public final class Metronome {
    public enum Beat: Sendable { case takeaway, top, impact }
    public private(set) var isRunning = false
    public private(set) var lastBeat: Beat?
    public init() {}
    /// Restarts with new settings when already running.
    public func start(_ settings: MetronomeSettings, volume: Double) { isRunning = true }
    public func stop() { isRunning = false }
}
