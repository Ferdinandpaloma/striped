#if DEBUG
import Foundation
import SwiftUI
import SwingAudio
import SwingCore
import SwingSession
import SwingStore
import SwingAnalytics

/// Small hand-made records for previews and screenshots. Always marked simulated.
enum Fixtures {
    static let settings: UserSettings = {
        var s = UserSettings(); s.hasCompletedOnboarding = true; s.useSimulatedSensors = true; return s
    }()

    static func timeline(start: TimeInterval, back: Double, down: Double) -> SwingTimeline {
        let top = start + back, impact = top + down
        return SwingTimeline(address: start - 0.6, takeaway: start, backswing: start + 0.18, top: top, transition: top + 0.02,
                             downswing: top + 0.07, impact: impact, followThrough: impact + 0.03, finish: impact + 0.65)
    }

    static func swing(_ index: Int, session: UUID, date: Date, club: Club = .iron, back: Double, down: Double,
                      withHead: Bool = true, withHips: Bool = true) -> SwingRecord {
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
            metrics.append(Metric(kind: .headYawRange, value: 11 + wobble * 2, provenance: .calculated, confidence: 0.7, sources: [.headphones]))
            quality.append(StreamQuality(source: .headphones, sampleRate: 25, completeness: 0.96, largestGap: 0.08))
        }
        if withHips {
            metrics.append(Metric(kind: .hipTurnBackswing, value: 43 + wobble, provenance: .estimated, confidence: 0.6, sources: [.phone]))
            metrics.append(Metric(kind: .hipToWristLag, value: 72 + wobble * 6, provenance: .estimated, confidence: 0.5, sources: [.watch, .phone]))
            quality.append(StreamQuality(source: .phone, sampleRate: 100, completeness: 1, largestGap: 0.01))
        }
        return SwingRecord(sessionID: session, index: index, date: date, club: club,
                           timeline: timeline(start: 10 + Double(index) * 12, back: back, down: down), metrics: metrics,
                           quality: quality, confidence: 0.84, isSimulated: true, isPracticeSwing: index == 5)
    }

    static func session(daysAgo: Int = 0, count: Int = 9, club: Club = .iron) -> SessionRecord {
        let id = UUID()
        let start = Date().addingTimeInterval(-Double(daysAgo) * 86_400 - 2_400)
        let swings = (1...count).map { i in
            swing(i, session: id, date: start.addingTimeInterval(Double(i) * 70), club: club,
                  back: 0.76 + 0.03 * Double(i % 4) - 0.004 * Double(daysAgo), down: 0.262 + 0.008 * Double(i % 3), withHead: i != 2)
        }
        let insight = CoachingInsight(
            ruleID: "tempo.spread", severity: .attention, title: "Even out your backswing time",
            explanation: "Your backswing length in time changes more from swing to swing than your downswing does.",
            evidence: "Backswing ranged from 0.76 s to 0.85 s across \(count) swings.",
            drill: Drill(name: "Count to the top", steps: ["Say “one, two, three” from takeaway to the top.", "Start down on “three”.",
                                                           "Hit five balls without changing the count."]),
            metric: .backswingDuration, confidence: 0.7)
        return SessionRecord(id: id, startDate: start, endDate: start.addingTimeInterval(1_500), activeDuration: 1_380, club: club,
                             swings: swings, sources: [.watch, .headphones, .phone], isSimulated: true, insights: [insight])
    }

    /// A rough three-sensor motion for one swing.
    static func capture(for swing: SwingRecord) -> MotionCapture {
        let t = swing.timeline
        func samples(rate: Double, amplitude: Double, axis: Vector3, rest: Quaternion, overshoot: Double) -> [MotionSample] {
            func angle(_ time: Double) -> Double {
                func ease(_ x: Double) -> Double { let c = min(1, max(0, x)); return c * c * (3 - 2 * c) }
                if time < t.top { return -amplitude * ease((time - t.takeaway) / t.backswingDuration) }
                if time < t.impact { let x = (time - t.top) / t.downswingDuration; return -amplitude * (1 - x * x) }
                return amplitude * overshoot * (1 - pow(1 - min(1, (time - t.impact) / 0.6), 2))
            }
            return stride(from: t.address - 0.8, through: t.finish + 0.4, by: 1 / rate).map { time in
                let q = Quaternion(angle: angle(time), axis: axis) * rest
                let rate = (angle(time + 0.004) - angle(time - 0.004)) / 0.008
                return MotionSample(timestamp: time, attitude: q, rotationRate: q.inverse.act(axis * rate),
                                    userAcceleration: [0.1, 0, 0], gravity: q.inverse.act([0, 0, -1]))
            }
        }
        let forearm = Quaternion(angle: -2.1, axis: [1, 0, 0]) * Quaternion(angle: .pi / 2, axis: [0, 0, 1])
        return MotionCapture(streams: [
            .watch: samples(rate: 100, amplitude: 3.1, axis: [0, 0.6, 0.8], rest: forearm, overshoot: 1),
            .headphones: samples(rate: 25, amplitude: 0.17, axis: [0, 0, 1], rest: .identity, overshoot: 3),
            .phone: samples(rate: 100, amplitude: 0.76, axis: [0, 0, 1], rest: .identity, overshoot: 1.6),
        ])
    }

    static func seed(_ store: any SessionStoring) async {
        guard ((try? await store.sessions()) ?? []).isEmpty else { return }
        for (day, count, club) in [(0, 9, Club.iron), (3, 14, .driver), (6, 11, .iron), (10, 8, .wedge), (15, 12, .iron)] {
            let session = session(daysAgo: day, count: count, club: club)
            try? await store.save(session)
            guard day == 0 else { continue }
            for (n, swing) in session.swings.enumerated() {
                for (source, samples) in capture(for: swing).streams {
                    try? await store.appendRaw(MotionBatch(sessionID: session.id, source: source, sequence: n, samples: samples, isSimulated: true))
                }
            }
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
        .tint(Palette.persimmon)
        .task {
            guard let store = try? SwingStore(inMemory: true) else { return }
            await Fixtures.seed(store)
            controller = PracticeController(store: store, analyzer: SwingAnalyzer(), coach: CoachingEngine(), feedback: nil,
                                            sources: [], simulatedSources: [], settings: Fixtures.settings)
            await library.reload(from: store)
        }
    }
}
#endif
