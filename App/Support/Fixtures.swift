#if DEBUG
import Foundation
import SwiftUI
import SwingAudio
import SwingCore
import SwingSession
import SwingStore
import SwingAnalytics
import SwingSimulation

/// Small hand-made records for previews and screenshots. Always marked simulated.
enum Fixtures {
    static let settings: UserSettings = {
        var s = UserSettings(); s.hasCompletedOnboarding = true; s.useSimulatedSensors = true
        s.goal = PracticeGoal(kind: .steadyTempo, startDate: .now); return s
    }()

    /// Simulated motion with known phase times for one fixture swing.
    static func motion(_ index: Int, club: Club, back: Double, down: Double) -> SwingScenario.Result {
        var scenario = SwingScenario(club: club, seed: UInt64(index))
        scenario.shape.backswing = back
        scenario.shape.downswing = down
        scenario.startTime = 1_000 + Double(index) * 12
        return scenario.generate()
    }

    static func swing(_ index: Int, session: UUID, date: Date, club: Club = .iron, back: Double, down: Double,
                      withHead: Bool = true, withHips: Bool = true, hasMotion: Bool = true, roll: Double? = nil, startLine: StartLine? = nil) -> SwingRecord {
        let wobble = Double(index % 4)
        var metrics = [
            Metric(kind: .backswingDuration, value: back, provenance: .calculated, confidence: 0.9, sources: [.watch]),
            Metric(kind: .downswingDuration, value: down, provenance: .estimated, confidence: 0.8, sources: [.watch]),
            Metric(kind: .tempoRatio, value: back / down, provenance: .estimated, confidence: 0.82, sources: [.watch]),
            Metric(kind: .peakWristAngularVelocity, value: 1180 + wobble * 35, provenance: .measured, confidence: 0.95, sources: [.watch]),
            Metric(kind: .wristRotationBackswing, value: 92 + wobble * 3, provenance: .calculated, confidence: 0.8, sources: [.watch]),
            Metric(kind: .wristRotationDownswing, value: 88 - wobble * 2, provenance: .calculated, confidence: 0.75, sources: [.watch]),
            Metric(kind: .peakWristSpeed, value: 8.1 + wobble * 0.2, provenance: .estimated, confidence: 0.4, sources: [.watch]),
        ]
        var quality = [StreamQuality(source: .watch, sampleRate: 100, completeness: 0.99, largestGap: 0.012, clockUncertainty: 0.006)]
        if withHead {
            metrics.append(Metric(kind: .headStability, value: 84 - wobble * 4, provenance: .calculated, confidence: 0.7, sources: [.headphones]))
            metrics.append(Metric(kind: .headPeakRotationAtImpact, value: 9 + wobble * 2.5, provenance: .calculated, confidence: 0.7, sources: [.headphones]))
            metrics.append(Metric(kind: .headYawRange, value: 11 + wobble * 2, provenance: .calculated, confidence: 0.7, sources: [.headphones]))
            quality.append(StreamQuality(source: .headphones, sampleRate: 25, completeness: 0.96, largestGap: 0.08))
        }
        if withHips {
            metrics.append(Metric(kind: .hipTurnBackswing, value: 43 + wobble, provenance: .estimated, confidence: 0.6, sources: [.phone]))
            metrics.append(Metric(kind: .hipTurnAtImpact, value: LaunchOptions.number(after: "-hipImpact") ?? 31 + wobble * 3, provenance: .estimated, confidence: 0.5, sources: [.phone]))
            metrics.append(Metric(kind: .hipToWristLag, value: 72 + wobble * 6, provenance: .estimated, confidence: 0.5, sources: [.watch, .phone]))
            quality.append(StreamQuality(source: .phone, sampleRate: 100, completeness: 1, largestGap: 0.01))
        }
        if club.stroke == .putt || club.stroke == .chip {
            metrics.append(Metric(kind: .strokeBalance, value: 1.12 - wobble * 0.06, provenance: .estimated, confidence: 0.6, sources: [.watch]))
        } else {
            metrics.append(Metric(kind: .swingPlaneAngle, value: 52 + wobble, provenance: .estimated, confidence: 0.55, sources: [.watch]))
            metrics.append(Metric(kind: .wristRotationAtImpact, value: roll ?? 4 + wobble * 2, provenance: .estimated, confidence: 0.45, sources: [.watch]))
            metrics.append(Metric(kind: .forearmSpeedAtImpact, value: 1_200 + wobble * 40, provenance: .estimated, confidence: 0.45, sources: [.watch]))
        }
        // Swings differ in shape as well as in size. Ends at the hip values above.
        let turn = withHips ? HipTurnCurve(degrees: (0..<HipTurnCurve.pointCount).map { point in
            let time = Double(point) / Double(HipTurnCurve.pointCount - 1), top = back / (back + down) - 0.03
            func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }
            let degrees = time < top ? -(43 + wobble) * ease(pow(time / top, 1 + wobble * 0.15))
                : -(43 + wobble) + (74 + wobble * 4) * ease((time - top) / (1 - top))
            return Float(degrees)
        }) : nil
        // Generating motion is slow, so only the latest session has it.
        let motion = hasMotion ? motion(index, club: club, back: back, down: down) : nil
        return SwingRecord(sessionID: session, index: index, date: date, club: club,
                           timeline: motion?.timeline ?? timeline(back: back, down: down), metrics: metrics,
                           quality: quality, confidence: 0.84, isSimulated: true, isPracticeSwing: index == 5,
                           label: index == 3 && club == .iron ? "7 iron" : nil, path: motion.flatMap(sketch), hipTurn: turn, startLine: startLine)
    }

    /// With `-face`: the oldest iron session has marked shots around a square of 4°, and the latest one has the face asked for.
    private static func face(_ index: Int, daysAgo: Int, club: Club) -> (roll: Double?, line: StartLine?) {
        guard let kind = LaunchOptions.text(after: "-face"), FaceCalibration.Family(club) == .irons else { return (nil, nil) }
        let wobble = [-1.5, 0.5, 1.5, -0.5][index % 4], isLeft = LaunchOptions.has("-leftHanded")
        if daysAgo == 0 {
            let rolls = ["open": -18.0, "square": 4, "closed": 26, "unsure": 13, "disagree": 26]
            return (rolls[kind].map { $0 + wobble }, nil)
        }
        guard daysAgo == 15 else { return (nil, nil) }
        let side = [0, 1, -1][index % 3] // 1 is closed
        let line: StartLine = side == 0 ? .straight : (side == 1) != isLeft ? .left : .right
        return (4 + (kind == "disagree" ? 0 : Double(side) * 20) + wobble, line)
    }

    private static func timeline(back: Double, down: Double) -> SwingTimeline {
        let top = 1_000 + back, impact = top + down
        return SwingTimeline(address: 999, takeaway: 1_000, backswing: 1_000 + back * 0.3, top: top, transition: top,
                             downswing: top + down * 0.3, impact: impact, followThrough: impact + 0.05, finish: impact + 0.6)
    }

    /// Points spread evenly over the swing, with the top and impact kept.
    private static func sketch(_ motion: SwingScenario.Result) -> PathSketch? {
        let points = estimatedHandPath(swing: motion.timeline, samples: motion.capture[.watch], settings: settings)
        guard let top = points.firstIndex(where: { $0.timestamp >= motion.timeline.top }),
              let impact = points.firstIndex(where: { $0.timestamp >= motion.timeline.impact }), top < impact else { return nil }
        let step = max(1, points.count / 28)
        let kept = Set(stride(from: 0, to: points.count, by: step)).union([top, impact]).sorted()
        return PathSketch(x: kept.map { Float(points[$0].position.x) }, y: kept.map { Float(points[$0].position.z) },
                          top: kept.firstIndex(of: top)!, impact: kept.firstIndex(of: impact)!)
    }

    static func session(daysAgo: Int = 0, count: Int = 9, club: Club = .iron, second: Club? = nil) -> SessionRecord {
        let id = UUID()
        let start = Date().addingTimeInterval(-Double(daysAgo) * 86_400 - 2_400)
        let swings = (1...count).map { i -> SwingRecord in
            let short = club.stroke == .putt || club.stroke == .chip
            let face = face(i, daysAgo: daysAgo, club: club)
            return swing(i, session: id, date: start.addingTimeInterval(Double(i) * 70), club: i > 6 ? second ?? club : club,
                         back: (short ? 0.58 : 0.76) + 0.03 * Double(i % 4) - 0.004 * Double(daysAgo),
                         down: (short ? 0.29 : 0.262) + 0.008 * Double(i % 3), withHead: i != 2, hasMotion: daysAgo == 0,
                         roll: face.roll, startLine: face.line)
        }
        let insight = CoachingInsight(
            ruleID: "tempo.spread", severity: .attention, title: "Even out your backswing time",
            explanation: "Your backswing length in time changes more from swing to swing than your downswing does.",
            evidence: "Backswing ranged from 0.76 s to 0.85 s across \(count) swings.",
            drill: Drill(name: "Count to the top", steps: ["Say “one, two, three” from takeaway to the top.", "Start down on “three”.",
                                                           "Hit five balls without changing the count."],
                         purpose: "Makes your backswing the same length in time.", metric: .tempoRatio),
            metric: .backswingDuration, confidence: 0.7)
        return SessionRecord(id: id, startDate: start, endDate: start.addingTimeInterval(1_500), activeDuration: 1_380, club: club,
                             swings: swings, sources: [.watch, .headphones, .phone], isSimulated: true, insights: [insight])
    }

    static func seed(_ store: any SessionStoring) async {
        guard ((try? await store.sessions()) ?? []).isEmpty else { return }
        let latest: Club = LaunchOptions.has("-seedPutts") ? .putter : .iron
        let second: Club? = LaunchOptions.has("-seedTwoClubs") ? .driver : nil
        for (day, count, club) in [(0, second == nil ? 9 : 13, latest), (3, 14, .driver), (6, 11, .iron), (10, 8, .wedge), (12, 9, .putter), (15, 12, .iron)] {
            let session = session(daysAgo: day, count: count, club: club, second: day == 0 ? second : nil)
            try? await store.save(session)
            guard day == 0 else { continue }
            for (n, swing) in session.swings.enumerated() {
                for (source, samples) in motion(swing.index, club: swing.club, back: swing.timeline.backswingDuration,
                                                 down: swing.timeline.downswingDuration).capture.streams {
                    try? await store.appendRaw(MotionBatch(sessionID: session.id, source: source, sequence: n, samples: samples, isSimulated: true))
                }
            }
        }
    }
}

/// The real coach with filled-in goal progress and usual ranges, for looking at screens without weeks of practice.
/// `-sampleCoach` uses it in the app.
struct SampleCoach: Coaching {
    private let engine = CoachingEngine()
    var drills: [Drill] { engine.drills }

    func insights(for session: SessionRecord, history: [SessionRecord], settings: UserSettings) -> [CoachingInsight] {
        engine.insights(for: session, history: history, settings: settings)
    }

    func progress(for goal: PracticeGoal, sessions: [SessionRecord], settings: UserSettings) -> GoalProgress {
        let values = sessions.sorted { $0.startDate < $1.startDate }.flatMap(\.countedSwings).compactMap { $0.value(goal.kind.metric) }
        let results = values.suffix(6).enumerated().map { $0.offset % 4 != 2 }
        return GoalProgress(goal: goal, level: 2, isComplete: false, currentSet: results, requiredHits: 7,
                            requirement: "\(goal.kind.metric.displayName) close to your average")
    }

    func usual(for stroke: StrokeType, sessions: [SessionRecord]) -> [UsualRange] {
        MetricKind.allCases.compactMap { kind in
            let means = sessions.sorted { $0.startDate < $1.startDate }.compactMap { session in
                session.swings.filter { $0.club.stroke == stroke }.statistics(kind)?.mean
            }
            guard means.count >= 2, let latest = means.last, let all = MetricStatistics(means) else { return nil }
            let spread = max(all.standardDeviation, abs(all.mean) * 0.03)
            let trend: UsualRange.Trend = switch MetricKind.allCases.firstIndex(of: kind)! % 3 { case 0: .same; case 1: .steadier; default: .drifting }
            return UsualRange(kind: kind, average: all.mean, low: all.mean - spread, high: all.mean + spread,
                              sessionCount: means.count, latest: latest, trend: trend)
        }
    }
}

/// Injects everything the app screens read, backed by an in-memory store with fixture sessions.
struct PreviewHost<Content: View>: View {
    @State private var controller: PracticeController?
    @State private var library = SessionLibrary()
    @State private var router = Router()
    @State private var metronome = Metronome()
    @ViewBuilder var content: () -> Content

    var body: some View {
        Group {
            if let controller, library.isLoaded {
                content().environment(controller).environment(library).environment(router).environment(metronome)
            } else { ProgressView() }
        }
        .tint(Palette.accent)
        .task {
            guard let store = try? SwingStore(inMemory: true) else { return }
            await Fixtures.seed(store)
            try? await store.saveSettings(Fixtures.settings)
            controller = PracticeController(store: store, analyzer: SwingAnalyzer(), coach: SampleCoach(), feedback: nil,
                                            sources: [], simulatedSources: [])
            await controller?.bootstrap()
            await library.reload(from: store)
        }
    }
}
#endif
