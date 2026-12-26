import Foundation

/// A live motion provider. Implementations map timestamps to the iPhone monotonic clock before emitting.
public protocol MotionSource: AnyObject, Sendable {
    var source: SensorSource { get }
    /// Current status followed by changes. Each call returns an independent stream.
    func statusUpdates() -> AsyncStream<DeviceStatus>
    /// Emits batches between `start` and `stop`. Each call returns an independent stream.
    func batches() -> AsyncStream<MotionBatch>
    /// Prompts for permission when needed. Must be safe to call repeatedly.
    func prepare() async
    func start(_ config: WatchSessionConfig) async throws
    func pause() async
    func resume() async
    func stop() async
    func clockOffset() async -> ClockOffset
}

/// Streaming detector for one source. Samples must arrive in time order.
public protocol SwingDetecting: Sendable {
    mutating func process(_ sample: MotionSample) -> DetectedSwing?
    /// Phase in progress, for live display.
    var currentPhase: SwingPhase? { get }
    mutating func reset()
}

public struct AnalysisContext: Sendable {
    public var club: Club
    public var settings: UserSettings
    public var calibrations: [SensorSource: SensorCalibration]
    public var clockOffsets: [SensorSource: ClockOffset]
    public init(club: Club, settings: UserSettings, calibrations: [SensorSource: SensorCalibration] = [:],
                clockOffsets: [SensorSource: ClockOffset] = [:]) {
        self.club = club; self.settings = settings; self.calibrations = calibrations; self.clockOffsets = clockOffsets
    }
}

public struct SwingAnalysis: Sendable, Hashable {
    public var metrics: [Metric]
    public var quality: [StreamQuality]
    public var confidence: Double
    public init(metrics: [Metric], quality: [StreamQuality], confidence: Double) {
        self.metrics = metrics; self.quality = quality; self.confidence = confidence
    }
}

public protocol SwingAnalyzing: Sendable {
    func makeDetector(source: SensorSource, club: Club, settings: UserSettings) -> any SwingDetecting
    /// `capture` covers address − 1 s through finish + 0.5 s where data exists.
    func analyze(_ swing: DetectedSwing, capture: MotionCapture, context: AnalysisContext) -> SwingAnalysis
    /// Baseline from ~2 s of address-position samples.
    func calibrate(source: SensorSource, samples: [MotionSample]) throws -> SensorCalibration
}

public protocol Coaching: Sendable {
    /// `history` holds earlier sessions, newest first.
    func insights(for session: SessionRecord, history: [SessionRecord], settings: UserSettings) -> [CoachingInsight]
}

@MainActor
public protocol FeedbackDelivering: AnyObject {
    func swingCompleted(_ swing: SwingRecord, settings: UserSettings)
    func sessionStarted(settings: UserSettings)
    func sessionStopped()
}

public protocol SessionStoring: Sendable {
    func loadSettings() async throws -> UserSettings
    func saveSettings(_ settings: UserSettings) async throws
    func loadCalibrations() async throws -> [SensorSource: SensorCalibration]
    func saveCalibration(_ calibration: SensorCalibration) async throws

    /// Newest first.
    func sessions() async throws -> [SessionRecord]
    func session(id: UUID) async throws -> SessionRecord?
    /// Inserts or replaces, including swings.
    func save(_ session: SessionRecord) async throws
    func deleteSession(id: UUID) async throws
    func deleteAllData() async throws

    /// Appends to the session's raw recording for that source.
    func appendRaw(_ batch: MotionBatch) async throws
    /// All raw samples in time order, duplicates removed.
    func rawCapture(sessionID: UUID) async throws -> MotionCapture
    /// Only the samples inside `range`, without decoding the rest of the session.
    func rawCapture(sessionID: UUID, in range: ClosedRange<TimeInterval>) async throws -> MotionCapture

    /// Writes a temporary file and returns its URL.
    func export(sessionIDs: [UUID], format: ExportFormat) async throws -> URL
}

public enum ExportFormat: String, Sendable, CaseIterable, Identifiable {
    /// One row per swing.
    case csv
    /// Sessions, swings, metrics.
    case json
    /// JSON plus raw samples.
    case jsonWithRaw
    public var id: String { rawValue }
}

/// Fan-out helper for providing independent `AsyncStream`s to several consumers.
public final class Broadcaster<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]
    private var latest: Element?
    private let replaysLatest: Bool

    public init(replaysLatest: Bool = false, initial: Element? = nil) {
        self.replaysLatest = replaysLatest
        latest = initial
    }

    public var current: Element? { lock.withLock { latest } }

    public func stream() -> AsyncStream<Element> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Element>.makeStream()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.continuations[id] = nil }
        }
        lock.withLock {
            if replaysLatest, let latest { continuation.yield(latest) }
            continuations[id] = continuation
        }
        return stream
    }

    public func send(_ element: Element) {
        // Yield inside the lock so concurrent senders keep a consistent order.
        lock.withLock {
            if replaysLatest { latest = element }
            for c in continuations.values { c.yield(element) }
        }
    }
}

public enum RemoteSessionEvent: Sendable {
    case start(WatchSessionConfig)
    case pause(UUID)
    case resume(UUID)
    case stop(UUID)
    /// Recorded while disconnected and delivered later. Timestamps are already on the iPhone clock.
    case imported(WatchSessionConfig, [MotionBatch])
}

/// Implemented by the watch source: sessions can be started, stopped or backfilled from the wrist.
public protocol RemoteSessionProviding: AnyObject, Sendable {
    func remoteEvents() -> AsyncStream<RemoteSessionEvent>
    func send(_ summary: SwingSummary) async
    /// Applies to the running session from now on.
    func changeClub(_ club: Club) async
}
