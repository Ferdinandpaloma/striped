import Foundation
import SwingCore
import Testing
@testable import SwingAnalytics

/// Usual ranges and goal progress.
@Suite struct HistoryTests {
    let engine = CoachingEngine()
    static let start = Date(timeIntervalSince1970: 1_700_000_000)

    /// One session per day; one swing every 30 s.
    func session(day: Double, club: Club = .iron, simulated: Bool = false, confidence: Double = 0.8,
                 _ kind: MetricKind, _ values: [Double]) -> SessionRecord {
        let id = UUID(), date = Self.start.addingTimeInterval(86400 * day)
        let line = SwingTimeline(address: 0, takeaway: 1, backswing: 1.2, top: 1.8, transition: 1.82, downswing: 1.87,
                                 impact: 2.07, followThrough: 2.1, finish: 2.6)
        return SessionRecord(id: id, startDate: date, club: club, swings: values.enumerated().map { i, v in
            SwingRecord(sessionID: id, index: i + 1, date: date.addingTimeInterval(30 * Double(i + 1)), club: club, timeline: line,
                        metrics: [Metric(kind: kind, value: v, provenance: .estimated, confidence: confidence, sources: [.watch])],
                        quality: [], confidence: confidence)
        }, isSimulated: simulated)
    }

    func session(day: Double, club: Club = .iron, simulated: Bool = false, confidence: Double = 0.8, _ tempos: [Double]) -> SessionRecord {
        session(day: day, club: club, simulated: simulated, confidence: confidence, .tempoRatio, tempos)
    }

    func noisy(_ mean: Double, _ deviation: Double, _ count: Int, seed: UInt64) -> [Double] {
        var random = SeededRandom(seed)
        return (0..<count).map { _ in mean + deviation * random.gaussian() }
    }

    // MARK: Usual

    @Test func usualNeedsEnoughSessionsAndSwings() throws {
        func tempo(_ s: [SessionRecord], _ stroke: StrokeType = .full) -> UsualRange? {
            engine.usual(for: stroke, sessions: s).first { $0.kind == .tempoRatio }
        }
        let past = (1...7).map { session(day: Double($0), noisy(3, 0.1, 10, seed: UInt64($0))) }
        #expect(tempo([]) == nil && tempo(Array(past.prefix(2))) == nil)
        let two = try #require(tempo(Array(past.prefix(3))))
        #expect(two.sessionCount == 2 && two.latest != nil)
        let all = try #require(tempo(past.shuffled()))
        #expect(all.sessionCount == 5)
        #expect(all.high - all.low < two.high - two.low + 0.01)
        #expect((all.low...all.high).contains(3) && all.latest == past[6].swings.statistics(.tempoRatio)?.mean)
        #expect(tempo(past, .putt) == nil)

        // Practice swings, uncertain swings, tiny sessions and simulated sessions change nothing.
        var practice = session(day: 6.5, noisy(6, 0.1, 10, seed: 9))
        for i in practice.swings.indices { practice.swings[i].isPracticeSwing = true }
        #expect(tempo(past + [practice, session(day: 6.6, confidence: 0.2, noisy(6, 0.1, 10, seed: 9)), session(day: 6.7, [6, 6]),
                              session(day: 6.8, simulated: true, noisy(6, 0.1, 10, seed: 9))]) == all)
    }

    @Test func trendsRespectChance() throws {
        func trend(_ latest: [Double], club: Club = .iron, seed: UInt64) -> UsualRange.Trend? {
            let past = (1...5).map { session(day: Double($0), noisy(3, 0.2, 12, seed: 100 * seed + UInt64($0))) }
            return engine.usual(for: .full, sessions: past + [session(day: 9, club: club, latest)]).first?.trend
        }
        // Nothing changed: the trend must nearly always say so.
        let same = (1...100).count { trend(noisy(3, 0.2, 12, seed: UInt64($0) + 9000), seed: UInt64($0)) == .same }
        #expect(same >= 88, "\(same)")
        #expect((1...20).allSatisfy { trend(noisy(3.8, 0.2, 12, seed: $0 + 500), seed: $0) == .drifting })
        #expect(trend(noisy(3, 0.6, 20, seed: 3), seed: 1) == .drifting)
        #expect(trend(noisy(3, 0.05, 20, seed: 3), seed: 1) == .steadier)
        // A driver session is not compared with iron sessions.
        #expect(trend(noisy(3.8, 0.2, 12, seed: 3), club: .driver, seed: 1) == nil)
    }

    // MARK: Goals

    func progress(_ kind: PracticeGoal.Kind, _ sessions: [SessionRecord], day: Double = 0, settings: UserSettings = UserSettings()) -> GoalProgress {
        engine.progress(for: PracticeGoal(kind: kind, startDate: Self.start.addingTimeInterval(86400 * day)), sessions: sessions, settings: settings)
    }

    @Test func setsPassLevels() {
        let empty = progress(.tempoOnTarget, [])
        #expect(empty.level == 1 && empty.requiredHits == 6 && empty.currentSet.isEmpty && !empty.isComplete)
        #expect(empty.requirement == "Tempo within 0.6 of 3.0 : 1")

        // Six hits and four misses pass level 1; the next three swings open a new set.
        let six = [3.0, 3.1, 2.9, 3.2, 3, 3, 5, 5, 5, 5]
        let passed = progress(.tempoOnTarget, [session(day: 1, six + [3, 5, 3])])
        #expect(passed.level == 2 && passed.currentSet == [true, false, true])
        // One hit fewer starts the set again.
        #expect(progress(.tempoOnTarget, [session(day: 1, [5] + six.dropFirst() + [3])]).level == 1)
        // Order of sessions does not matter, and nothing before the start counts.
        let days = [session(day: 1, six), session(day: 2, [3, 3])]
        #expect(progress(.tempoOnTarget, days) == progress(.tempoOnTarget, days.reversed()))
        #expect(progress(.tempoOnTarget, days, day: 1.5).currentSet == [true, true])

        let done = progress(.tempoOnTarget, [session(day: 1, Array(repeating: 3, count: 63))])
        #expect(done.isComplete && done.level == GoalProgress.highestLevel && done.currentSet.isEmpty)
    }

    @Test func onlySwingsWithMeaningCount() {
        let putts = session(day: 1, club: .putter, [2, 2, 3.5]), irons = session(day: 2, [3, 3, 3, 3])
        #expect(progress(.smoothPutting, [putts, irons]).currentSet == [true, true, false])
        // Each club is judged by its own target.
        #expect(progress(.tempoOnTarget, [putts, irons]).currentSet == [true, true, false, true, true, true, true])
        #expect(progress(.quietHead, [irons]).currentSet.isEmpty)
        var practice = irons
        practice.swings[0].isPracticeSwing = true
        #expect(progress(.tempoOnTarget, [practice]).currentSet.count == 3)
        #expect(progress(.hipsFirst, [session(day: 1, club: .chip, .hipToWristLag, [50])]).currentSet.isEmpty)
        #expect(progress(.fullerTurn, [session(day: 1, club: .chip, .hipTurnBackswing, [50])]).currentSet.isEmpty)

        #expect(progress(.quietHead, [session(day: 1, .headPeakRotationAtImpact, [12, 40])]).currentSet == [true, false])
        #expect(progress(.fullerTurn, [session(day: 1, .hipTurnBackswing, [30, 20])]).currentSet == [true, false])
        #expect(progress(.hipsFirst, [session(day: 1, .hipToWristLag, [25, -5])]).currentSet == [true, false])
        var custom = UserSettings()
        custom.targets[.iron] = SwingTargets(tempoRatio: 2, tempoTolerance: 0.1, backswingDuration: 0.6)
        #expect(progress(.tempoOnTarget, [irons], settings: custom).currentSet == [false, false, false, false])
    }

    @Test func steadinessIsJudgedAgainstTheGolfer() {
        // This golfer swings at 4.2, far from any target, and that is fine here.
        let before = session(day: -1, [4.2, 4.1, 4.3, 4.2]), after = session(day: 1, [4.3, 4.1, 5.5, 4.2])
        let known = progress(.steadyTempo, [before, after])
        #expect(known.currentSet == [true, true, false, true])
        #expect(known.requirement == "Tempo within 0.63 of your usual 4.2 : 1")
        // Without earlier swings the first three only set the reference.
        #expect(progress(.steadyTempo, [after]).currentSet.count == 1)
        #expect(progress(.repeatablePlane, [session(day: 1, .swingPlaneAngle, [50, 51, 50, 52, 65])]).currentSet == [true, false])
    }

    @Test func everyLevelAsksForMore() {
        for kind in PracticeGoal.Kind.allCases {
            let levels = engine.goalConfiguration.levels(kind)
            #expect(levels.count == GoalProgress.highestLevel)
            let grows = kind == .fullerTurn || kind == .hipsFirst
            for (a, b) in zip(levels, levels.dropFirst()) {
                #expect(b.hits >= a.hits && b.hits <= GoalProgress.setSize && (grows ? b.limit > a.limit : b.limit < a.limit), "\(kind)")
            }
            #expect(!progress(kind, []).requirement.isEmpty)
        }
    }

    @Test func progressIsFastWithYearsOfSessions() {
        let sessions = (0..<300).map { session(day: Double($0) - 150, noisy(3, 0.2, 50, seed: UInt64($0) + 1)) }
        let elapsed = ContinuousClock().measure { _ = progress(.steadyTempo, sessions) }
        // Generous: unoptimised build on a shared machine.
        #expect(elapsed < .seconds(1.5))
    }
}
