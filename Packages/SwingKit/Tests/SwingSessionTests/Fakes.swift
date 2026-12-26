import Foundation
import SwingCore
import SwingSession
import SwingStore

/// Reports a swing 0.5 s after a rotation-rate peak above 10 rad/s.
struct FakeDetector: SwingDetecting {
    let source: SensorSource
    private var peak: MotionSample?
    init(source: SensorSource) { self.source = source }
    var currentPhase: SwingPhase? { peak == nil ? nil : .downswing }

    mutating func process(_ sample: MotionSample) -> DetectedSwing? {
        if sample.rotationRateMagnitude > max(10, peak?.rotationRateMagnitude ?? 0) { peak = sample }
        guard let impact = peak?.timestamp, sample.timestamp >= impact + 0.5 else { return nil }
        peak = nil
        return DetectedSwing(source: source, timeline: SwingTimeline(
            address: impact - 2, takeaway: impact - 1, backswing: impact - 0.9, top: impact - 0.25, transition: impact - 0.25,
            downswing: impact - 0.2, impact: impact, followThrough: impact + 0.02, finish: impact + 0.5), confidence: 0.9)
    }
    mutating func reset() { peak = nil }
}

struct FakeAnalyzer: SwingAnalyzing {
    func makeDetector(source: SensorSource, club: Club, settings: UserSettings) -> any SwingDetecting { FakeDetector(source: source) }

    func analyze(_ swing: DetectedSwing, capture: MotionCapture, context: AnalysisContext) -> SwingAnalysis {
        SwingAnalysis(metrics: [Metric(kind: .tempoRatio, value: 3, provenance: .calculated, confidence: 1, sources: [swing.source])],
                      quality: SensorSource.allCases.filter { !capture[$0].isEmpty }.map {
                          StreamQuality(source: $0, sampleRate: 50, completeness: 1, largestGap: 0.02)
                      }, confidence: swing.confidence)
    }

    func calibrate(source: SensorSource, samples: [MotionSample]) throws -> SensorCalibration {
        guard samples.count >= 100 else { throw SwingError.calibrationFailed("Not enough data.") }
        return SensorCalibration(source: source, date: Date(), addressAttitude: samples[0].attitude, deviceToBody: .identity,
                                 gyroBias: .zero, stillness: 0, quality: 1)
    }
}

struct FakeCoach: Coaching {
    func insights(for session: SessionRecord, history: [SessionRecord], settings: UserSettings) -> [CoachingInsight] {
        [CoachingInsight(ruleID: "count", severity: .info, title: "Count", explanation: "",
                         evidence: "\(session.swings.count) swings, \(history.count) earlier", confidence: 1)]
    }
    func progress(for goal: PracticeGoal, sessions: [SessionRecord], settings: UserSettings) -> GoalProgress {
        GoalProgress(goal: goal, level: 1, isComplete: false, currentSet: sessions.flatMap(\.swings).map { _ in true },
                     requiredHits: 6, requirement: "Any swing")
    }
    func usual(for stroke: StrokeType, sessions: [SessionRecord]) -> [UsualRange] { [] }
    var drills: [Drill] { [] }
}

@MainActor final class FakeFeedback: FeedbackDelivering {
    var swings: [SwingRecord] = [], started = 0, stopped = 0
    func swingCompleted(_ swing: SwingRecord, settings: UserSettings) { swings.append(swing) }
    func sessionStarted(settings: UserSettings) { started += 1 }
    func sessionStopped() { stopped += 1 }
}

/// Emits only what the test sends.
final class FakeSource: MotionSource, RemoteSessionProviding, @unchecked Sendable {
    let source: SensorSource
    let statuses: Broadcaster<DeviceStatus>
    let output = Broadcaster<MotionBatch>()
    let remote = Broadcaster<RemoteSessionEvent>()
    private let lock = NSLock()
    private var _calls: [String] = [], _config: WatchSessionConfig?, _summaries: [SwingSummary] = [], sequence = 0
    var startError: SwingError?
    var pauseDelay: Duration?, resumeDelay: Duration?, startDelay: Duration?
    /// Sent from inside `start`, `pause` and `stop`, as hardware sources flush their buffers.
    var onStart: (@Sendable (FakeSource) -> Void)?, onPause: (@Sendable (FakeSource) -> Void)?, onStop: (@Sendable (FakeSource) -> Void)?

    init(_ source: SensorSource) {
        self.source = source
        statuses = Broadcaster(replaysLatest: true, initial: DeviceStatus(source: source, state: .ready))
    }

    var calls: [String] { lock.withLock { _calls } }
    var config: WatchSessionConfig? { lock.withLock { _config } }
    var summaries: [SwingSummary] { lock.withLock { _summaries } }
    private func log(_ call: String) { lock.withLock { _calls.append(call) } }

    func statusUpdates() -> AsyncStream<DeviceStatus> { statuses.stream() }
    func batches() -> AsyncStream<MotionBatch> { output.stream() }
    func remoteEvents() -> AsyncStream<RemoteSessionEvent> { remote.stream() }
    func prepare() async { log("prepare") }
    func start(_ config: WatchSessionConfig) async throws {
        log("start")
        if let startError { throw startError }
        if let startDelay { try? await Task.sleep(for: startDelay) }
        lock.withLock { _config = config }
        onStart?(self)
    }
    func pause() async {
        if let pauseDelay { try? await Task.sleep(for: pauseDelay) }
        log("pause")
        onPause?(self)
    }
    func resume() async {
        if let resumeDelay { try? await Task.sleep(for: resumeDelay) }
        log("resume")
    }
    func stop() async { log("stop"); onStop?(self) }
    func clockOffset() async -> ClockOffset { .zero }
    func changeClub(_ club: Club) async { log("club \(club.rawValue)") }
    func send(_ summary: SwingSummary) async { lock.withLock { _summaries.append(summary) } }

    /// 50 Hz stillness over `range` with a swing-like peak at each impact.
    func emit(_ range: Range<Double>, impacts: [Double] = [], session: UUID? = nil, isSimulated: Bool = false) {
        guard let id = session ?? config?.sessionID else { return }
        output.send(Self.batch(source, range, impacts: impacts, session: id, sequence: lock.withLock { sequence += 1; return sequence },
                               isSimulated: isSimulated))
    }

    static func batch(_ source: SensorSource, _ range: Range<Double>, impacts: [Double] = [], session: UUID,
                      sequence: Int = 0, isSimulated: Bool = false) -> MotionBatch {
        let samples = (Int((range.lowerBound * 50).rounded())..<Int((range.upperBound * 50).rounded())).map { i in
            let isImpact = impacts.contains { Int(($0 * 50).rounded()) == i }
            return MotionSample(timestamp: Double(i) / 50, attitude: .identity, rotationRate: [isImpact ? 20 : 0, 0, 0],
                                userAcceleration: .zero, gravity: [0, 0, -1])
        }
        return MotionBatch(sessionID: session, source: source, sequence: sequence, samples: samples, isSimulated: isSimulated)
    }
}

/// A real store behind a slow, full or locked disk.
final class FaultyStore: SessionStoring, @unchecked Sendable {
    let base: SwingStore
    private let lock = NSLock()
    private var _delay: Duration?, _error: SwingError?, _settingsError: SwingError?
    var delay: Duration? { get { lock.withLock { _delay } } set { lock.withLock { _delay = newValue } } }
    /// Thrown by every write of a session or recording.
    var writeError: SwingError? { get { lock.withLock { _error } } set { lock.withLock { _error = newValue } } }
    var settingsError: SwingError? { get { lock.withLock { _settingsError } } set { lock.withLock { _settingsError = newValue } } }
    init(_ base: SwingStore) { self.base = base }

    private func write() async throws {
        if let delay { try? await Task.sleep(for: delay) }
        if let writeError { throw writeError }
    }
    func loadSettings() async throws -> UserSettings {
        if let settingsError { throw settingsError }
        return try await base.loadSettings()
    }
    func saveSettings(_ settings: UserSettings) async throws { try await base.saveSettings(settings) }
    func loadCalibrations() async throws -> [SensorSource: SensorCalibration] { try await base.loadCalibrations() }
    func saveCalibration(_ calibration: SensorCalibration) async throws { try await base.saveCalibration(calibration) }
    func sessions() async throws -> [SessionRecord] { try await base.sessions() }
    func session(id: UUID) async throws -> SessionRecord? { try await base.session(id: id) }
    func save(_ session: SessionRecord) async throws { try await write(); try await base.save(session) }
    func deleteSession(id: UUID) async throws { try await base.deleteSession(id: id) }
    func deleteAllData() async throws { try await base.deleteAllData() }
    func appendRaw(_ batch: MotionBatch) async throws { try await write(); try await base.appendRaw(batch) }
    func nextRawTime(sessionID: UUID, from time: TimeInterval) async throws -> TimeInterval? {
        if let delay, time == -.infinity { try? await Task.sleep(for: delay) }
        return try await base.nextRawTime(sessionID: sessionID, from: time)
    }
    func rawCapture(sessionID: UUID, in range: ClosedRange<TimeInterval>) async throws -> MotionCapture {
        try await base.rawCapture(sessionID: sessionID, in: range)
    }
    func export(sessionIDs: [UUID], format: ExportFormat) async throws -> URL { try await base.export(sessionIDs: sessionIDs, format: format) }
    func backup() async throws -> URL { try await base.backup() }
    func restore(from url: URL) async throws -> Int { try await base.restore(from: url) }
}

@MainActor final class FakeLabels: ShotLabelListening {
    var permissionDelay: Duration?, isListening = false
    private(set) var say: (@MainActor (String, Club) -> Void)?
    func start(onLabel: @escaping @MainActor (String, Club) -> Void) async throws {
        if let permissionDelay { try? await Task.sleep(for: permissionDelay) }
        isListening = true
        say = onLabel
    }
    func stop() { isListening = false }
}

/// Polls instead of sleeping for a fixed time.
@MainActor func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(15)
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(3))
    }
    return true
}

@MainActor struct Rig {
    let watch = FakeSource(.watch), headphones = FakeSource(.headphones), phone = FakeSource(.phone)
    let feedback = FakeFeedback(), labels = FakeLabels(), store: SwingStore, faults: FaultyStore, controller: PracticeController

    init(sources: [SensorSource] = [.watch, .headphones, .phone], store: SwingStore? = nil, analyzer: any SwingAnalyzing = FakeAnalyzer()) throws {
        self.store = try store ?? SwingStore(inMemory: true)
        faults = FaultyStore(self.store)
        controller = PracticeController(store: faults, analyzer: analyzer, coach: FakeCoach(), feedback: feedback, labels: labels,
                                        sources: [watch, headphones, phone].filter { sources.contains($0.source) }, simulatedSources: [])
    }

    /// Lets already sent batches reach the controller.
    func settle() async { try? await Task.sleep(for: .milliseconds(60)) }
}
