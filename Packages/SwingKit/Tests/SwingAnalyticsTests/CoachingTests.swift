import Foundation
import SwingCore
import Testing
@testable import SwingAnalytics

@Suite struct CoachingTests {
    let engine = CoachingEngine()

    func session(_ count: Int, club: Club = .iron, day: Double = 0, simulated: Bool = false,
                 confidence: Double = 0.8, completeness: Double = 1, _ values: (Int) -> [MetricKind: Double]) -> SessionRecord {
        let id = UUID(), date = Date(timeIntervalSince1970: 1_700_000_000 + 86400 * day)
        let line = SwingTimeline(address: 0, takeaway: 1, backswing: 1.2, top: 1.8, transition: 1.82, downswing: 1.87,
                                 impact: 2.07, followThrough: 2.1, finish: 2.6)
        let swings = (0..<count).map { i in
            SwingRecord(sessionID: id, index: i + 1, date: date, club: club, timeline: line,
                        metrics: values(i).map { Metric(kind: $0.key, value: $0.value, provenance: .estimated, confidence: confidence, sources: [.watch]) },
                        quality: [StreamQuality(source: .watch, sampleRate: 100, completeness: completeness, largestGap: 0.01, clockUncertainty: 0.005)],
                        confidence: confidence)
        }
        return SessionRecord(id: id, startDate: date, club: club, swings: swings, isSimulated: simulated)
    }

    func rules(_ s: SessionRecord, history: [SessionRecord] = []) -> [String] {
        engine.insights(for: s, history: history, settings: UserSettings()).map(\.ruleID)
    }

    @Test func staysSilentWithoutEvidence() {
        #expect(rules(session(0) { _ in [:] }).isEmpty)
        #expect(rules(session(2) { _ in [.tempoRatio: 1.5] }).isEmpty)
        #expect(rules(session(8, confidence: 0.2) { _ in [.tempoRatio: 1.5] }).allSatisfy { $0.hasPrefix("data.") })
        var practice = session(8) { _ in [.tempoRatio: 1.5] }
        for i in practice.swings.indices { practice.swings[i].isPracticeSwing = true }
        #expect(rules(practice).isEmpty)
    }

    @Test func tempoRules() throws {
        let quick = session(8) { i in [.tempoRatio: 2.1 + 0.02 * Double(i % 3), .backswingDuration: 0.6] }
        let found = engine.insights(for: quick, history: [], settings: UserSettings())
        #expect(found.first?.ruleID == "tempo.quick")
        #expect(found.contains { $0.ruleID == "backswing.rushed" })
        let tempo = try #require(found.first)
        #expect(tempo.evidence.contains("2.1 : 1") && tempo.evidence.contains("8 swings") && tempo.evidence.contains("3.0 : 1"))
        #expect((tempo.drill?.steps.count ?? 0) >= 3)
        // Same input, same output, identity included.
        #expect(engine.insights(for: quick, history: [], settings: UserSettings()) == found)

        #expect(rules(session(8) { _ in [.tempoRatio: 4.2] }).first == "tempo.slow")
        let steady = rules(session(8) { i in [.tempoRatio: 3 + 0.03 * Double(i % 2)] })
        #expect(steady.contains("tempo.onTarget") && steady.contains("tempo.steady"))
        #expect(rules(session(8) { i in [.tempoRatio: i % 2 == 0 ? 2.2 : 3.8] }).contains("tempo.variable"))
        // The golfer's own target decides.
        var custom = UserSettings()
        custom.targets[.iron] = SwingTargets(tempoRatio: 2.1, backswingDuration: 0.6)
        #expect(engine.insights(for: quick, history: [], settings: custom).allSatisfy { $0.severity == .positive })
    }

    @Test func bodyRules() {
        #expect(rules(session(6) { _ in [.headPeakRotationAtImpact: 32] }) == ["head.rotation"])
        #expect(rules(session(6) { _ in [.headPeakRotationAtImpact: 12] }).isEmpty)
        #expect(rules(session(6) { _ in [.hipTurnBackswing: 24] }) == ["hip.turn"])
        #expect(rules(session(6, club: .putter) { _ in [.hipTurnBackswing: 1] }).isEmpty)
        #expect(rules(session(6) { _ in [.hipToWristLag: -40] }) == ["sequence.wristFirst"])
        #expect(rules(session(6) { _ in [.hipToWristLag: 50] }) == ["sequence.hipsFirst"])
        #expect(rules(session(6) { _ in [.hipToWristLag: 3] }).isEmpty) // within clock error
        #expect(rules(session(6) { i in [.swingPlaneAngle: 45 + 16 * Double(i % 2)] }) == ["plane.variable"])
    }

    @Test func fatigueHistoryAndData() {
        let tiring = session(18) { i in [.peakWristAngularVelocity: 1200 - 12 * Double(i) + 10 * Double(i % 2)] }
        #expect(rules(tiring) == ["session.fatigue"])
        #expect(rules(session(9) { i in [.peakWristAngularVelocity: 1200 - 30 * Double(i)] }).isEmpty)

        let past = [3.0, 2, 1].map { day in session(8, day: day) { _ in [.tempoRatio: 2.0] } }
        let now = session(8, day: 5) { _ in [.tempoRatio: 2.6] }
        #expect(rules(now, history: past).contains("history.tempoCloser"))
        #expect(!rules(now, history: [past[0]]).contains("history.tempoCloser"))
        let simulated = past.map { s in var s = s; s.isSimulated = true; return s }
        #expect(!rules(now, history: simulated).contains("history.tempoCloser"))
        #expect(rules(session(8, day: 5) { _ in [.tempoRatio: 1.4] }, history: past).contains("history.tempoFurther"))

        #expect(rules(session(6, completeness: 0.6) { _ in [:] }) == ["data.gaps"])
    }
}
