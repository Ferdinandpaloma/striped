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
        lock.withLock { _config = config }
        onStart?(self)
    }
    func pause() async { log("pause"); onPause?(self) }
    func resume() async { log("resume") }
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

/// Polls instead of sleeping for a fixed time.
@MainActor func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(3))
    }
    return true
}

@MainActor struct Rig {
    let watch = FakeSource(.watch), headphones = FakeSource(.headphones), phone = FakeSource(.phone)
    let feedback = FakeFeedback(), store: SwingStore, controller: PracticeController

    init(sources: [SensorSource] = [.watch, .headphones, .phone], store: SwingStore? = nil) throws {
        self.store = try store ?? SwingStore(inMemory: true)
        controller = PracticeController(store: self.store, analyzer: FakeAnalyzer(), coach: FakeCoach(), feedback: feedback,
                                        sources: [watch, headphones, phone].filter { sources.contains($0.source) }, simulatedSources: [])
    }

    /// Lets already sent batches reach the controller.
    func settle() async { try? await Task.sleep(for: .milliseconds(60)) }
}
