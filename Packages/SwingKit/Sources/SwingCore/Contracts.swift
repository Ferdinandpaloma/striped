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
    /// Details for the diagnostics screen.
    func diagnostics() async -> [DiagnosticItem]
}

extension MotionSource {
    public func diagnostics() async -> [DiagnosticItem] { [] }
}

/// Streaming detector for one source. Samples must arrive in time order.
public protocol SwingDetecting: Sendable {
    mutating func process(_ sample: MotionSample) -> DetectedSwing?
    /// Phase in progress, for live display.
    var currentPhase: SwingPhase? { get }
    mutating func reset()
    /// Decisions since the last call.
    mutating func takeEvents() -> [DetectionEvent]
}

extension SwingDetecting {
    public mutating func takeEvents() -> [DetectionEvent] { [] }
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
    public var path: PathSketch?
    public var hipTurn: HipTurnCurve?
    public init(metrics: [Metric], quality: [StreamQuality], confidence: Double, path: PathSketch? = nil, hipTurn: HipTurnCurve? = nil) {
        self.metrics = metrics; self.quality = quality; self.confidence = confidence; self.path = path; self.hipTurn = hipTurn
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
    /// Sessions in any order. Only swings after the goal's start count.
    func progress(for goal: PracticeGoal, sessions: [SessionRecord], settings: UserSettings) -> GoalProgress
    /// Normal ranges for one kind of stroke, from the latest sessions that used it. Metrics without enough data are absent.
    func usual(for stroke: StrokeType, sessions: [SessionRecord]) -> [UsualRange]
    /// Every drill the coach can suggest.
    var drills: [Drill] { get }
}

/// Hears club names spoken before a shot.
@MainActor
public protocol ShotLabelListening: AnyObject {
    /// Starts listening; `onLabel` gets the words to show and the matching club. Throws a `SwingError` when not permitted.
    func start(onLabel: @escaping @MainActor (String, Club) -> Void) async throws
    func stop()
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
    /// The raw samples inside `range` in time order, duplicates removed, without decoding the rest of the session.
    func rawCapture(sessionID: UUID, in range: ClosedRange<TimeInterval>) async throws -> MotionCapture
    /// Time of the first raw sample of any sensor at or after `time`.
    func nextRawTime(sessionID: UUID, from time: TimeInterval) async throws -> TimeInterval?

    /// Writes a temporary file and returns its URL.
    func export(sessionIDs: [UUID], format: ExportFormat) async throws -> URL
    /// Everything needed to move to another iPhone: sessions, raw recordings, settings and calibrations.
    func backup() async throws -> URL
    /// Adds the sessions of a backup that are not here yet, and returns how many. Existing data is never replaced.
    func restore(from url: URL) async throws -> Int
}

extension SessionStoring {
    /// The whole recording. Hundreds of megabytes for a long session, so prefer reading a range.
    public func rawCapture(sessionID: UUID) async throws -> MotionCapture {
        try await rawCapture(sessionID: sessionID, in: -.infinity ... .infinity)
    }
}

public enum ExportFormat: String, Sendable, CaseIterable, Identifiable {
    /// One row per swing.
    case csv
    /// Sessions, swings, metrics.
    case json
    /// JSON plus raw samples.
    case jsonWithRaw
    /// One row per raw sample.
    case rawCSV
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
    /// The golfer marked a swing that was not counted. iPhone clock.
    case missedSwing(UUID, at: TimeInterval)
    /// Recorded while disconnected and delivered later. Timestamps are already on the iPhone clock.
    /// Call the closure once with whether the data is safely stored; until then the sender keeps its copy.
    case imported(WatchSessionConfig, [MotionBatch], stored: @Sendable (Bool) -> Void)
}

/// Implemented by the watch source: sessions can be started, stopped or backfilled from the wrist.
public protocol RemoteSessionProviding: AnyObject, Sendable {
    func remoteEvents() -> AsyncStream<RemoteSessionEvent>
    func send(_ summary: SwingSummary) async
    /// Applies to the running session from now on.
    func changeClub(_ club: Club) async
}
