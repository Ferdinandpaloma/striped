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

    /// Four earlier sessions and today's, with small natural variation around `usual`.
    func today(_ now: [MetricKind: Double], usual: [MetricKind: Double], club: Club = .iron, count: Int = 10, spread: Double = 0.02,
               todaySpread: Double? = nil, seed: UInt64 = 1, settings: UserSettings = UserSettings()) -> [CoachingInsight] {
        var random = SeededRandom(seed)
        func make(_ day: Double, _ values: [MetricKind: Double], _ spread: Double) -> SessionRecord {
            session(count, club: club, day: day) { _ in values.mapValues { $0 * (1 + spread * random.gaussian()) } }
        }
        let past = [4.0, 3, 2, 1].map { make($0, usual, spread) }
        return engine.insights(for: make(9, usual.merging(now) { $1 }, todaySpread ?? spread), history: past, settings: settings)
    }

    static let normal: [MetricKind: Double] = [
        .tempoRatio: 3, .backswingDuration: 0.8, .headPeakRotationAtImpact: 14, .headPitchRange: 6, .hipTurnBackswing: 42,
        .hipTurnAtImpact: 25, .hipToWristLag: 45, .swingPlaneAngle: 52, .wristRotationAtImpact: 12, .wristRotationBackswing: 45,
        .followThroughRotation: 150, .peakWristAngularVelocity: 1300, .planeDeviation: 4,
    ]

    @Test func unchangedSessionGetsPraiseAndARhythmDrill() throws {
        let found = today([:], usual: Self.normal)
        let first = try #require(found.first)
        #expect(first.ruleID == "usual.unchanged" && first.severity == .positive && first.drill?.metric == .tempoRatio)
        #expect(first.evidence.contains("3.0 : 1") && first.evidence.contains("12 other measurements"))
        // It is only said when nothing needs work.
        #expect(!today([.hipTurnBackswing: 25], usual: Self.normal).contains { $0.ruleID == "usual.unchanged" })
    }

    @Test(arguments: [
        (MetricKind.headPeakRotationAtImpact, 18.5, "usual.headPeakRotationAtImpact.higher"), (.hipTurnBackswing, 36, "usual.hipTurnBackswing.lower"),
        (.hipToWristLag, 28, "usual.hipToWristLag.lower"), (.swingPlaneAngle, 60, "usual.swingPlaneAngle.higher"),
        (.wristRotationAtImpact, 2, "usual.wristRotationAtImpact.lower"), (.followThroughRotation, 100, "usual.followThroughRotation.lower"),
    ] as [(MetricKind, Double, String)])
    func changesFromUsualComeFirstAndQuoteNumbers(kind: MetricKind, value: Double, rule: String) throws {
        let first = try #require(today([kind: value], usual: Self.normal).first)
        #expect(first.ruleID == rule)
        #expect(first.metric == kind && first.drill != nil)
        #expect(first.evidence.contains("10 swings") && first.evidence.contains("4 sessions") && first.evidence.contains("usual range"))
    }

    @Test func spreadIsComparedWithUsualSpread() {
        #expect(today([:], usual: [.tempoRatio: 3], spread: 0.02, todaySpread: 0.09).contains { $0.ruleID == "usual.tempoRatio.looser" })
        #expect(today([:], usual: [.tempoRatio: 3], count: 20, spread: 0.1, todaySpread: 0.065).allSatisfy { $0.severity == .positive })
    }

    /// With nothing really different, the coach should rarely claim that something is.
    @Test func chanceRarelyLooksLikeAChange() {
        let claims = (1...60).count { seed in
            today([:], usual: Self.normal, spread: 0.05, seed: UInt64(seed)).contains { $0.severity != .positive && $0.ruleID.hasPrefix("usual.") }
        }
        #expect(claims <= 12, "\(claims) of 60 sessions")
    }

    @Test func shortGameRules() throws {
        let putts = engine.insights(for: session(8, club: .putter) { _ in [.tempoRatio: 2, .strokeBalance: 0.5] }, history: [], settings: UserSettings())
        let follow = try #require(putts.first)
        #expect(follow.ruleID == "short.follow" && follow.evidence.contains("5.0°") && follow.evidence.contains("10°"))
        #expect(rules(session(8, club: .chip) { _ in [.strokeBalance: 0.7] }).isEmpty)
        #expect(rules(session(8, club: .iron) { _ in [.strokeBalance: 0.4] }).isEmpty)
        #expect(rules(session(8, club: .pitch) { i in [.peakWristAngularVelocity: i % 2 == 0 ? 300 : 500] }) == ["short.pace"])
        #expect(rules(session(8, club: .putter) { _ in [.hipToWristLag: -60] }).isEmpty)
        #expect(rules(session(8, club: .putter) { i in [.swingPlaneAngle: i % 2 == 0 ? 40 : 80] }).isEmpty)
        // Every drill suits the stroke.
        for club in Club.allCases {
            let bad = session(20, club: club) { i in
                [.tempoRatio: i % 2 == 0 ? 1.2 : 1.8, .backswingDuration: 0.3, .headPeakRotationAtImpact: 60, .strokeBalance: 0.3,
                 .peakWristAngularVelocity: 900 - 25 * Double(i), .swingPlaneAngle: 40 + 20 * Double(i % 2), .hipTurnBackswing: 10]
            }
            let found = engine.insights(for: bad, history: [], settings: UserSettings())
            #expect(found.contains { $0.severity == .attention })
            for drill in found.compactMap(\.drill) { #expect(drill.strokes?.contains(club.stroke) ?? true, "\(club) \(drill.name)") }
        }
    }

    @Test func wristHipAndSessionShape() {
        #expect(rules(session(8) { i in [.wristRotationAtImpact: i % 2 == 0 ? -15 : 15] }) == ["wrist.variableRoll"])
        #expect(rules(session(8) { _ in [.hipTurnAtImpact: -8] }) == ["hip.closedAtImpact"])
        #expect(rules(session(8) { _ in [.headPeakRotationAtImpact: 4] }) == ["head.quiet"])
        let loosening = session(24) { i in [.tempoRatio: 3 + (i < 12 ? 0.05 : 0.5) * (i % 2 == 0 ? 1 : -1)] }
        #expect(rules(loosening).contains("session.looser"))
    }

    @Test func mixedClubsAreComparedWithTheirOwnTargets() throws {
        func mixed(_ driver: Double, _ iron: Double) -> SessionRecord {
            var s = session(14) { i in [.tempoRatio: (i < 6 ? driver : iron) + 0.05 * Double(i % 2)] }
            for i in 0..<6 { s.swings[i].club = .driver }
            return s
        }
        let found = engine.insights(for: mixed(2.2, 3), history: [], settings: UserSettings())
        let clubs = try #require(found.first { $0.ruleID == "clubs.tempo" })
        #expect(clubs.evidence.contains("Driver: 2.2 : 1 over 6 swings") && clubs.evidence.contains("Iron: 3.0 : 1 over 8 swings"))
        // The other notes say which swings they mean.
        #expect(found.filter { $0.ruleID != "clubs.tempo" }.allSatisfy { $0.evidence.contains("8 iron swings") })
        #expect(rules(mixed(3, 3)).contains("clubs.steady"))
        var settings = UserSettings()
        settings.targets[.driver] = SwingTargets(tempoRatio: 2.2, backswingDuration: 0.7)
        #expect(!engine.insights(for: mixed(2.2, 3), history: [], settings: settings).contains { $0.ruleID == "clubs.tempo" })
    }

    @Test func theChosenGoalLeadsAndDrillsRotate() throws {
        let poor = session(8) { _ in [.tempoRatio: 2.2, .hipTurnBackswing: 20] }
        var settings = UserSettings()
        #expect(engine.insights(for: poor, history: [], settings: settings).first?.metric == .tempoRatio)
        settings.goal = PracticeGoal(kind: .fullerTurn, startDate: .distantPast)
        settings.targets[.iron] = SwingTargets(tempoRatio: 2.7, backswingDuration: 0.8, hipTurnDegrees: 45)
        #expect(engine.insights(for: poor, history: [], settings: settings).first?.metric == .hipTurnBackswing)

        var before = session(8, day: -1) { _ in [.tempoRatio: 2.2] }
        before.insights = engine.insights(for: before, history: [], settings: UserSettings())
        let next = engine.insights(for: poor, history: [before], settings: UserSettings())
        #expect(next.first?.ruleID == before.insights.first?.ruleID && next.first?.drill != before.insights.first?.drill)
    }

    @Test func drillCatalogueIsComplete() {
        let drills = engine.drills
        #expect((28...40).contains(drills.count))
        #expect(Set(drills.map(\.name)).count == drills.count)
        #expect(drills.allSatisfy { $0.steps.count >= 3 && $0.purpose?.isEmpty == false && $0.metric != nil && $0.strokes?.isEmpty != true })
        for stroke in StrokeType.allCases { #expect(drills.count { $0.strokes?.contains(stroke) ?? true } >= 6, "\(stroke)") }
    }
}
