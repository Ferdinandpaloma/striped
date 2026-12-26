import Foundation
import SwingCore

/// Deterministic, rule-based coaching from recorded metrics. Every insight quotes the numbers behind it.
/// With too few or too uncertain swings a rule stays silent.
public struct CoachingEngine: Coaching {
    public struct Configuration: Sendable {
        /// Metrics below this confidence are ignored.
        public var minimumMetricConfidence = 0.35
        public var minimumSwings = 3
        /// For rules about spread.
        public var minimumSwingsForSpread = 5
        public var minimumSwingsForFatigue = 12
        /// Relative standard deviation of tempo.
        public var variableTempo = 0.12
        public var steadyTempo = 0.06
        /// Relative distance from the golfer's backswing target.
        public var backswingTolerance = 0.18
        public var abruptTransition: TimeInterval = 0.035
        public var variablePlaneDegrees = 5.0
        public var fatigueSpeedDrop = 0.07
        /// Swings in each half of a session before the halves are compared for rhythm.
        public var minimumSwingsPerHalf = 8
        /// Spread of forearm roll at impact, degrees. Timing error alone explains a few degrees.
        public var variableRollDegrees = 10.0
        public var steadyPlaneDegrees = 2.0
        /// Hips further than this behind their address position at impact, degrees.
        public var closedHipsDegrees = 3.0
        /// Through over back. Shorter follow-throughs than this are mentioned.
        public var shortPuttBalance = 0.8
        public var shortStrokeBalance = 0.6
        /// Relative spread of the peak rate in short strokes.
        public var variablePace = 0.15
        /// Difference in tempo miss between clubs.
        public var clubTempoDifference = 0.4
        public var minimumHistorySessions = 2
        /// Metrics that must all be normal before the session is called unchanged.
        public var minimumUnchangedMetrics = 3
        /// Share of the other metrics that may still be outside their range.
        public var unchangedAllowance = 0.15
        public var maximumUsualChanges = 2
        public var maximumInsights = 6
        public init() {}
    }

    public var configuration = Configuration()
    public var usualConfiguration = UsualConfiguration()
    public var goalConfiguration = GoalConfiguration()

    public init() {}

    public func insights(for session: SessionRecord, history: [SessionRecord], settings: UserSettings) -> [CoachingInsight] {
        let real = session.swings.filter { !$0.isPracticeSwing }
        guard let club = Self.mainClub(real, preferred: session.club) else { return [] }
        // Simulated and real sessions are never compared.
        let past = history.filter { $0.id != session.id && $0.isSimulated == session.isSimulated && $0.startDate < session.startDate }
            .sorted { $0.startDate > $1.startDate }
        let swings = real.filter { $0.club == club }
        let earlier = past.lazy.map { $0.swings.filter { !$0.isPracticeSwing && $0.club == club } }
            .filter { [least = usualConfiguration.minimumSwings] in $0.count >= least }
        let recent = Array(earlier.prefix(usualConfiguration.maximumLookback))
        let data = Data(swings: swings, minimum: configuration.minimumMetricConfidence, stroke: club.stroke,
                        noun: swings.count == real.count ? "swings" : Self.noun(club),
                        usual: usual(latest: swings, earlier: recent))
        let targets = settings.targets(for: club)

        var found: [Finding] = []
        found += tempoTarget(data, targets)
        found += tempoConsistency(data)
        found += backswing(data, targets)
        found += transition(data)
        found += head(data, targets)
        found += hips(data, targets)
        found += sequence(data)
        found += plane(data)
        found += wrist(data)
        found += shortStrokes(data)
        found += fatigue(data)
        found += progress(data, earlier: recent, club: club, targets: targets)
        found += clubs(real, main: club, settings: settings)
        found += usualChanges(data, besides: found)
        found += dataQuality(real)
        if found.allSatisfy({ $0.severity == .positive }) { found += unchanged(data) }

        // Attention before information before praise; then by how far outside normal the numbers are,
        // weighted by confidence. What the golfer chose to work on counts more. Rule ID breaks ties so the order
        // never changes between runs.
        let order: [CoachingInsight.Severity: Int] = [.attention: 0, .info: 1, .positive: 2]
        func rank(_ f: Finding) -> (Int, Double, String) {
            let chosen = f.metric != nil && f.metric == settings.goal?.kind.metric
            return (order[f.severity]!, -min(3, f.weight) * f.confidence * (chosen ? 1.5 : 1), f.rule)
        }
        found.sort { rank($0) < rank($1) }
        // Suggest something new rather than last session's drill, and nothing twice.
        var used = Set(past.first?.insights.compactMap(\.drill?.name) ?? [])
        return found.prefix(configuration.maximumInsights).map { finding in
            let suited = finding.drills.filter { $0.strokes?.contains(club.stroke) ?? true }
            let drill = suited.first { !used.contains($0.name) } ?? suited.first
            if let drill { used.insert(drill.name) }
            return CoachingInsight(id: Self.stableID(session.id, finding.rule), ruleID: finding.rule, severity: finding.severity,
                                   title: finding.title, explanation: finding.explanation, evidence: finding.evidence,
                                   drill: drill, metric: finding.metric, confidence: min(1, finding.confidence))
        }
    }

    // MARK: Rules

    private func tempoTarget(_ data: Data, _ targets: SwingTargets) -> [Finding] {
        guard let s = data.series(.tempoRatio, atLeast: configuration.minimumSwings), targets.tempoRatio > 0 else { return [] }
        let difference = s.mean - targets.tempoRatio
        let evidence = "Tempo averaged \(ratio(s.mean)) over \(s.count) \(data.noun). Your target is \(ratio(targets.tempoRatio)).\(data.usualNote(.tempoRatio))"
        // The average has to be outside the tolerance by more than its own uncertainty.
        if abs(difference) <= targets.tempoTolerance {
            return [Finding(rule: "tempo.onTarget", severity: .positive, weight: 1, title: "Tempo on target",
                            explanation: "Your backswing and downswing are in the proportion you are aiming for.",
                            evidence: evidence, metric: .tempoRatio, confidence: s.confidence)]
        }
        guard abs(difference) > targets.tempoTolerance + s.standardError else { return [] }
        let weight = abs(difference) / max(targets.tempoTolerance, 0.1)
        return difference < 0
            ? [Finding(rule: "tempo.quick", severity: .attention, weight: weight, title: "Give the backswing more time",
                       explanation: "Your backswing is short in time compared with your downswing.",
                       evidence: evidence, drills: [.countedTempo, .humOneNote, .waistHighRhythm, .feetTogether, .metronomePutts, .stepBeat, .eyesShut, .nearFar], metric: .tempoRatio, confidence: s.confidence)]
            : [Finding(rule: "tempo.slow", severity: .attention, weight: weight, title: "Swing through with more intent",
                       explanation: "Your backswing is long in time compared with your downswing.",
                       evidence: evidence, drills: [.brushThrough, .finishLow, .metronomePutts, .humOneNote, .stepBeat], metric: .tempoRatio, confidence: s.confidence)]
    }

    private func tempoConsistency(_ data: Data) -> [Finding] {
        guard let s = data.series(.tempoRatio, atLeast: configuration.minimumSwingsForSpread), s.mean > 0 else { return [] }
        let variation = s.deviation / s.mean
        let evidence = "Tempo ranged from \(ratio(s.minimum)) to \(ratio(s.maximum)) over \(s.count) \(data.noun), a typical variation of \(percent(variation))."
        if variation >= configuration.variableTempo {
            return [Finding(rule: "tempo.variable", isSpread: true, severity: .attention, weight: 0.8 * variation / configuration.variableTempo,
                            title: "Repeat one tempo",
                            explanation: "The timing of your swing changes noticeably from one swing to the next.",
                            evidence: evidence, drills: [.metronomePutts, .sameSwingThree, .speedLadder, .waistHighRhythm, .feetTogether, .stepBeat, .eyesShut, .nearFar], metric: .tempoRatio, confidence: s.confidence)]
        }
        guard variation <= configuration.steadyTempo else { return [] }
        return [Finding(rule: "tempo.steady", isSpread: true, severity: .positive, weight: 1.2, title: "Repeatable tempo",
                        explanation: "Your swing timing barely changed between swings.",
                        evidence: evidence, metric: .tempoRatio, confidence: s.confidence)]
    }

    private func backswing(_ data: Data, _ targets: SwingTargets) -> [Finding] {
        guard let s = data.series(.backswingDuration, atLeast: configuration.minimumSwings), targets.backswingDuration > 0 else { return [] }
        let relative = s.mean / targets.backswingDuration - 1
        guard abs(relative) > configuration.backswingTolerance,
              abs(s.mean - targets.backswingDuration) > 2 * s.standardError else { return [] }
        let evidence = "Your backswing averaged \(seconds(s.mean)) over \(s.count) \(data.noun). Your target is \(seconds(targets.backswingDuration)).\(data.usualNote(.backswingDuration))"
        let weight = 0.9 * abs(relative) / configuration.backswingTolerance
        return relative < 0
            ? [Finding(rule: "backswing.rushed", severity: .attention, weight: weight, title: "Slow the takeaway",
                       explanation: "The club is reaching the top sooner than you planned.",
                       evidence: evidence, drills: [.lowAndSlow, .countedTempo, .feetTogether, .metronomePutts], metric: .backswingDuration, confidence: s.confidence)]
            : [Finding(rule: "backswing.slow", severity: .info, weight: weight, title: "Keep the backswing moving",
                       explanation: "The club is taking longer to reach the top than you planned.",
                       evidence: evidence, drills: [.flowingStart, .humOneNote, .metronomePutts], metric: .backswingDuration, confidence: s.confidence)]
    }

    /// Time from the reversal until the downswing reaches a fifth of its peak rate.
    private func transition(_ data: Data) -> [Finding] {
        let usable = data.swings.filter { ($0.metric(.tempoRatio)?.confidence ?? 0) >= 0.5 && $0.club.stroke == .full }
        guard usable.count >= configuration.minimumSwingsForSpread,
              let s = Series(usable.map { ($0.timeline.downswing - $0.timeline.top, $0.metric(.tempoRatio)!.confidence) }),
              s.mean + s.standardError < configuration.abruptTransition else { return [] }
        return [Finding(rule: "transition.abrupt", severity: .info, weight: configuration.abruptTransition / max(s.mean, 0.01),
                        title: "Let the change of direction settle",
                        explanation: "Your hands speed up almost immediately after they change direction at the top.",
                        evidence: "Your downswing was under way \(milliseconds(s.mean)) after the top on average, over \(s.count) \(data.noun).",
                        drills: [.pauseAtTop, .humOneNote, .breatheOut], metric: .tempoRatio, confidence: 0.7 * s.confidence)]
    }

    private func head(_ data: Data, _ targets: SwingTargets) -> [Finding] {
        guard let limit = targets.maxHeadRotationDegrees,
              let s = data.series(.headPeakRotationAtImpact, atLeast: configuration.minimumSwings) else { return [] }
        if s.mean + s.standardError < 0.5 * limit {
            return [Finding(rule: "head.quiet", severity: .positive, weight: 0.8, title: "A quiet head",
                            explanation: "Your head had turned very little from address by estimated impact.",
                            evidence: "Head rotation at estimated impact averaged \(degrees(s.mean)) over \(s.count) \(data.noun). Your limit is \(degrees(limit)).",
                            metric: .headPeakRotationAtImpact, confidence: s.confidence)]
        }
        guard s.mean - s.standardError > limit else { return [] }
        return [Finding(rule: "head.rotation", severity: .attention, weight: s.mean / max(limit, 1),
                        title: "Keep your head quieter through impact",
                        explanation: "Your head has turned away from its address position by the time you reach the ball. This is head rotation, not head position.",
                        evidence: "Head rotation at estimated impact averaged \(degrees(s.mean)) over \(s.count) \(data.noun). Your limit is \(degrees(limit)).\(data.usualNote(.headPeakRotationAtImpact))",
                        drills: [.watchTheSpot, .shadowTee, .listenForIt, .capPeak], metric: .headPeakRotationAtImpact, confidence: s.confidence)]
    }

    private func hips(_ data: Data, _ targets: SwingTargets) -> [Finding] {
        var found: [Finding] = []
        if let target = targets.hipTurnDegrees, target > 0,
           let s = data.series(.hipTurnBackswing, atLeast: configuration.minimumSwings), s.mean + s.standardError < 0.75 * target {
            found.append(Finding(rule: "hip.turn", severity: .attention, weight: 0.7 * target / max(s.mean, target / 4),
                                 title: "Turn your hips more going back",
                                 explanation: "Your hips are turning less in the backswing than your target. The phone moves with your clothing, so treat this as an estimate.",
                                 evidence: "Hip turn averaged \(degrees(s.mean)) over \(s.count) \(data.noun). Your target is \(degrees(target)).\(data.usualNote(.hipTurnBackswing))",
                                 drills: [.beltBuckle, .wallTurn, .levelBelt], metric: .hipTurnBackswing, confidence: s.confidence))
        }
        if data.stroke == .full, let s = data.series(.hipTurnAtImpact, atLeast: configuration.minimumSwings),
           s.mean + 2 * s.standardError < -configuration.closedHipsDegrees {
            found.append(Finding(rule: "hip.closedAtImpact", severity: .info, weight: abs(s.mean) / 10,
                                 title: "Hips not back to square at impact",
                                 explanation: "Your hips were still turned away from the target, compared with address, when you reached the ball. This is an estimate from the phone.",
                                 evidence: "At estimated impact your hips were \(degrees(abs(s.mean))) short of their address position on average, over \(s.count) \(data.noun).",
                                 drills: [.heelPlant, .stepThrough, .pumpTwice, .strikeFreeze], metric: .hipTurnAtImpact, confidence: s.confidence))
        }
        return found
    }

    private func sequence(_ data: Data) -> [Finding] {
        // In chips and putts the hips hardly have a fastest moment.
        guard !data.stroke.needsWristSensor,
              let s = data.series(.hipToWristLag, atLeast: configuration.minimumSwingsForSpread) else { return [] }
        // Clock error shifts every swing alike, so averaging does not remove it.
        let clock = data.swings.filter { $0.metric(.hipToWristLag) != nil }.map { swing in
            swing.quality.reduce(0) { $0 + $1.clockUncertainty * $1.clockUncertainty }.squareRoot()
        }.max() ?? 0
        let margin = 1000 * clock + s.standardError
        let evidence = "Hip rotation peaked \(milliseconds(abs(s.mean) / 1000)) \(s.mean >= 0 ? "before" : "after") wrist rotation on average, over \(s.count) \(data.noun). Sensor clocks agree to about \(milliseconds(clock))."
        if s.mean < -margin {
            return [Finding(rule: "sequence.wristFirst", severity: .attention, weight: 1.2, title: "Start down with your hips",
                            explanation: "Your wrist reached its fastest rotation before your hips did.",
                            evidence: evidence, drills: [.stepThrough, .heelPlant, .pumpTwice, .leadArm], metric: .hipToWristLag, confidence: s.confidence)]
        }
        // Leading by less than usual is the more useful thing to say.
        guard s.mean > margin, data.usual[.hipToWristLag]?.levelChange != -1 else { return [] }
        return [Finding(rule: "sequence.hipsFirst", severity: .positive, weight: 0.9, title: "Hips are leading",
                        explanation: "Your hips reach their fastest rotation before your wrist does.",
                        evidence: evidence, metric: .hipToWristLag, confidence: s.confidence)]
    }

    private func plane(_ data: Data) -> [Finding] {
        guard data.stroke != .putt, let s = data.series(.swingPlaneAngle, atLeast: configuration.minimumSwingsForSpread) else { return [] }
        let evidence = "Hand plane angle ranged from \(degrees(s.minimum)) to \(degrees(s.maximum)) over \(s.count) \(data.noun), a typical variation of \(degrees(s.deviation))."
        if s.deviation > configuration.variablePlaneDegrees {
            return [Finding(rule: "plane.variable", isSpread: true, severity: .attention,
                            weight: 0.7 * s.deviation / configuration.variablePlaneDegrees, title: "Groove one swing path",
                            explanation: "The tilt of your downswing changes from swing to swing.",
                            evidence: evidence, drills: [.halfSpeedPath, .windowCheck, .headcoverLane, .buttonsTogether, .sameScuff],
                            metric: .swingPlaneAngle, confidence: s.confidence)]
        }
        guard s.deviation < configuration.steadyPlaneDegrees else { return [] }
        return [Finding(rule: "plane.steady", isSpread: true, severity: .positive, weight: 0.8, title: "One plane, again and again",
                        explanation: "Your hands came down on nearly the same tilt every time.",
                        evidence: evidence, metric: .swingPlaneAngle, confidence: s.confidence)]
    }

    private func wrist(_ data: Data) -> [Finding] {
        guard !data.stroke.needsWristSensor,
              let s = data.series(.wristRotationAtImpact, atLeast: configuration.minimumSwingsForSpread),
              s.deviation > configuration.variableRollDegrees else { return [] }
        return [Finding(rule: "wrist.variableRoll", isSpread: true, severity: .info, weight: 0.7 * s.deviation / configuration.variableRollDegrees,
                        title: "Forearm roll changes at impact",
                        explanation: "Your forearm was rolled to different angles when you reached the ball. This is the forearm, not the clubface.",
                        evidence: "Forearm roll at estimated impact ranged from \(degrees(s.minimum)) to \(degrees(s.maximum)) over \(s.count) \(data.noun), a typical variation of \(degrees(s.deviation)).",
                        drills: [.toeCheck, .splitHands], metric: .wristRotationAtImpact, confidence: s.confidence)]
    }

    /// Putts, chips and pitches: length through against length back, and repeatable pace.
    private func shortStrokes(_ data: Data) -> [Finding] {
        guard data.stroke != .full else { return [] }
        var found: [Finding] = []
        let limit = data.stroke == .putt ? configuration.shortPuttBalance : configuration.shortStrokeBalance
        if let s = data.series(.strokeBalance, atLeast: configuration.minimumSwings), s.mean + 2 * s.standardError < limit {
            found.append(Finding(rule: "short.follow", severity: .attention, weight: limit / max(s.mean, 0.2),
                                 title: "Let the stroke run through",
                                 explanation: "Your stroke moved clearly less after the ball than before it.",
                                 evidence: "For every 10° of rotation going back there were \(degrees(10 * s.mean)) going through, averaged over \(s.count) \(data.noun).",
                                 drills: [.coinPendulum, .finishLow, .clockHours], metric: .strokeBalance, confidence: s.confidence))
        }
        if let s = data.series(.peakWristAngularVelocity, atLeast: configuration.minimumSwingsForSpread), s.mean > 0,
           s.deviation / s.mean > configuration.variablePace {
            found.append(Finding(rule: "short.pace", isSpread: true, severity: .info, weight: 0.6 * s.deviation / s.mean / configuration.variablePace,
                                 title: "Your pace varied",
                                 explanation: "The speed of your stroke changed from one to the next. That is expected if you played to different distances. If you did not, work on one length.",
                                 evidence: "Peak wrist rotation ranged from \(rate(s.minimum)) to \(rate(s.maximum)) over \(s.count) \(data.noun), a typical variation of \(percent(s.deviation / s.mean)).",
                                 drills: [.puttingLadder, .threeLengths, .towelTarget], metric: .peakWristAngularVelocity, confidence: s.confidence))
        }
        return found
    }

    /// Early swings against late ones.
    private func fatigue(_ data: Data) -> [Finding] {
        var found: [Finding] = []
        let speeds = data.values(.peakWristAngularVelocity), third = speeds.count / 3
        if speeds.count >= configuration.minimumSwingsForFatigue, let early = Series(Array(speeds.prefix(third))),
           let late = Series(Array(speeds.suffix(third))), early.mean > 0 {
            let drop = 1 - late.mean / early.mean
            if drop > configuration.fatigueSpeedDrop, early.mean - late.mean > 2 * hypot(early.standardError, late.standardError) {
                found.append(Finding(rule: "session.fatigue", severity: .info, weight: drop / configuration.fatigueSpeedDrop,
                                     title: "Your swing slowed during the session",
                                     explanation: "Late swings were slower than early ones, which can be a sign of tiredness. A break or a shorter session may help.",
                                     evidence: "Peak wrist rotation fell from \(rate(early.mean)) in the first \(third) \(data.noun) to \(rate(late.mean)) in the last \(third), down \(percent(drop)).",
                                     drills: [.freshStart, .lastFive], metric: .peakWristAngularVelocity, confidence: min(early.confidence, late.confidence)))
            }
        }
        let tempos = data.values(.tempoRatio), half = tempos.count / 2
        if half >= configuration.minimumSwingsPerHalf, let early = Series(Array(tempos.prefix(half))), let late = Series(Array(tempos.suffix(half))) {
            let change = spreadChange(SessionSpread(late), variance: early.deviation * early.deviation, freedom: half - 1)
            let evidence = "Tempo typically varied by \(plainRatio(early.deviation)) in the first \(half) \(data.noun) and by \(plainRatio(late.deviation)) in the last \(half)."
            if change > 0 {
                found.append(Finding(rule: "session.looser", isSpread: true, severity: .info, weight: 1, title: "Your rhythm loosened late on",
                                     explanation: "Your timing was less repeatable in the second half. Shorter groups with a rest between them may help.",
                                     evidence: evidence, drills: [.freshStart, .sameSwingThree], metric: .tempoRatio,
                                     confidence: min(early.confidence, late.confidence)))
            } else if change < 0 {
                found.append(Finding(rule: "session.settled", isSpread: true, severity: .positive, weight: 1, title: "You settled in",
                                     explanation: "Your timing became more repeatable as the session went on.",
                                     evidence: evidence, metric: .tempoRatio, confidence: min(early.confidence, late.confidence)))
            }
        }
        return found
    }

    private func progress(_ data: Data, earlier: [[SwingRecord]], club: Club, targets: SwingTargets) -> [Finding] {
        guard let now = data.series(.tempoRatio, atLeast: configuration.minimumSwingsForSpread) else { return [] }
        let means = Array(earlier.compactMap {
            Series($0.values(.tempoRatio, minimum: configuration.minimumMetricConfidence), atLeast: configuration.minimumSwingsForSpread)?.mean
        }.prefix(usualConfiguration.maximumSessions))
        guard means.count >= configuration.minimumHistorySessions, let before = Series(means.map { ($0, 1) }) else { return [] }
        let oldError = means.map { abs($0 - targets.tempoRatio) }.reduce(0, +) / Double(means.count)
        let newError = abs(now.mean - targets.tempoRatio)
        let change = oldError - newError
        guard abs(change) > max(0.5 * targets.tempoTolerance, 2 * now.standardError) else { return [] }
        let evidence = "Tempo averaged \(ratio(now.mean)) today over \(now.count) swings and \(ratio(before.mean)) across your last \(means.count) \(club.displayName.lowercased()) sessions. Your target is \(ratio(targets.tempoRatio))."
        return change > 0
            ? [Finding(rule: "history.tempoCloser", severity: .positive, weight: 1.5, title: "Tempo is getting closer to your target",
                       explanation: "This session was nearer your target than your recent ones.",
                       evidence: evidence, metric: .tempoRatio, confidence: now.confidence)]
            : [Finding(rule: "history.tempoFurther", severity: .info, weight: 1, title: "Tempo moved away from your target",
                       explanation: "This session was further from your target than your recent ones.",
                       evidence: evidence, drills: [.countedTempo, .humOneNote, .waistHighRhythm, .feetTogether, .metronomePutts], metric: .tempoRatio, confidence: now.confidence)]
    }

    /// Tempo in each club against that club's own target.
    private func clubs(_ swings: [SwingRecord], main: Club, settings: UserSettings) -> [Finding] {
        let series = Dictionary(grouping: swings, by: \.club).compactMap { club, swings -> (club: Club, tempo: Series, miss: Double)? in
            guard club.stroke == main.stroke, let s = Series(swings.values(.tempoRatio, minimum: configuration.minimumMetricConfidence),
                                                             atLeast: configuration.minimumSwingsForSpread) else { return nil }
            return (club, s, s.mean - settings.targets(for: club).tempoRatio)
        }.sorted { ($0.miss, $0.club.rawValue) < ($1.miss, $1.club.rawValue) }
        guard series.count >= 2, let low = series.first, let high = series.last else { return [] }
        let difference = high.miss - low.miss, error = hypot(low.tempo.standardError, high.tempo.standardError)
        let confidence = min(low.tempo.confidence, high.tempo.confidence)
        let evidence = [low, high].map {
            "\($0.club.displayName): \(ratio($0.tempo.mean)) over \($0.tempo.count) swings, target \(ratio(settings.targets(for: $0.club).tempoRatio))."
        }.joined(separator: " ")
        if difference > max(configuration.clubTempoDifference, 2 * error) {
            return [Finding(rule: "clubs.tempo", severity: .info, weight: difference / configuration.clubTempoDifference,
                            title: "Your rhythm changes with the club",
                            explanation: "You swung these two clubs to clearly different rhythms. The other notes are about your \(Self.noun(main)).",
                            evidence: evidence, drills: [.clubRotation, .humOneNote, .wedgeThenWood], metric: .tempoRatio, confidence: confidence)]
        }
        guard difference + error < 0.5 * configuration.clubTempoDifference else { return [] }
        return [Finding(rule: "clubs.steady", severity: .positive, weight: 1.1, title: "One rhythm for every club",
                        explanation: "Your tempo carried over from club to club. The other notes are about your \(Self.noun(main)).",
                        evidence: evidence, metric: .tempoRatio, confidence: confidence)]
    }

    /// Changes from the golfer's own usual ranges, unless a rule above already covers that side of the metric.
    private func usualChanges(_ data: Data, besides found: [Finding]) -> [Finding] {
        let changes = UsualRule.all.compactMap { rule -> Finding? in
            guard rule.strokes?.contains(data.stroke) ?? true, let u = data.usual[rule.metric],
                  u.range.sessionCount >= usualConfiguration.minimumSessionsForChange, let latest = u.range.latest,
                  rule.change == (rule.change.isSpread ? UsualRule.Change(spread: u.spreadChange) : UsualRule.Change(level: u.levelChange)),
                  !found.contains(where: { $0.metric == rule.metric && $0.isSpread == rule.change.isSpread }),
                  let s = data.series(rule.metric, atLeast: usualConfiguration.minimumSwings) else { return nil }
            let format = rule.metric.formatted, name = rule.metric.displayName, sessions = u.range.sessionCount
            let evidence = rule.change.isSpread
                ? "\(name) typically varied by \(spread(rule.metric, u.latestSpread ?? 0)) over \(s.count) \(data.noun), compared with \(spread(rule.metric, u.usualSpread)) in your last \(sessions) sessions."
                : "\(name) averaged \(format(latest)) over \(s.count) \(data.noun). Your usual range is \(format(u.range.low)) to \(format(u.range.high)), from \(sessions) sessions."
            return Finding(rule: "usual.\(rule.metric.rawValue).\(rule.change.rawValue)", isSpread: rule.change.isSpread, severity: rule.severity,
                           weight: rule.change.isSpread ? 0.9 : 0.8 * u.distance, title: rule.title, explanation: rule.explanation,
                           evidence: evidence, drills: rule.drills, metric: rule.metric, confidence: 0.9 * s.confidence)
        }
        let ranked = changes.sorted { a, b in
            let first = (a.severity == .attention ? 1 : 0, a.weight * a.confidence)
            return first > (b.severity == .attention ? 1 : 0, b.weight * b.confidence)
        }
        return Array(ranked.prefix(configuration.maximumUsualChanges))
    }

    /// Nothing to work on and nothing different: say so, and suggest keeping the rhythm.
    private func unchanged(_ data: Data) -> [Finding] {
        let compared = data.usual.values.filter { $0.range.latest != nil }
        let others = compared.filter { $0.range.kind != .tempoRatio }
        // With many measurements, chance alone puts one outside its range now and then.
        let outside = others.count { $0.range.trend == .drifting }
        guard compared.count >= configuration.minimumUnchangedMetrics,
              Double(outside) <= configuration.unchangedAllowance * Double(others.count),
              data.usual[.tempoRatio]?.range.trend != .drifting, let tempo = data.usual[.tempoRatio]?.range, let latest = tempo.latest,
              let s = data.series(.tempoRatio, atLeast: configuration.minimumSwings) else { return [] }
        return [Finding(rule: "usual.unchanged", severity: .positive, weight: 3, title: "Just like your recent sessions",
                        explanation: "This session measured much like your usual swing, with nothing that needs work first. Keep the rhythm fresh with a simple drill.",
                        evidence: "Tempo averaged \(ratio(latest)), inside your usual \(ratio(tempo.low)) to \(ratio(tempo.high)). Of \(others.count) other measurements, \(others.count - outside) were normal for you too.",
                        drills: [.metronomePutts, .humOneNote, .sameSwingThree], metric: .tempoRatio, confidence: s.confidence)]
    }

    private func dataQuality(_ swings: [SwingRecord]) -> [Finding] {
        guard swings.count >= configuration.minimumSwings else { return [] }
        var worst: (source: SensorSource, count: Int, completeness: Double)?
        for source in SensorSource.allCases {
            let all = swings.compactMap { $0.quality.first { $0.source == source } }
            let poor = all.filter { $0.completeness < 0.85 || $0.largestGap > 0.15 }
            guard poor.count >= configuration.minimumSwings, Double(poor.count) >= 0.3 * Double(all.count),
                  poor.count > worst?.count ?? 0 else { continue }
            worst = (source, poor.count, poor.map(\.completeness).reduce(0, +) / Double(poor.count))
        }
        if let worst {
            let name = worst.source.displayName
            let advice = switch worst.source {
            case .watch: "Keep the iPhone within a few metres and the watch strap snug."
            case .headphones: "Seat both earbuds firmly and keep the iPhone close."
            case .phone: "Keep the phone snug in the same pocket for the whole session."
            case .externalLeadArm, .externalTrailArm: "Check the sensor's battery and strap, and keep the iPhone close."
            }
            return [Finding(rule: "data.gaps", severity: .info, weight: 2, title: "\(name) data had gaps",
                            explanation: "Some measurements for these swings are less certain or missing. \(advice)",
                            evidence: "\(worst.count) of \(swings.count) swings had interrupted \(name) data; on average \(percent(worst.completeness)) of readings arrived.",
                            confidence: 0.9)]
        }
        let uncertain = swings.filter { $0.confidence < 0.4 }.count
        guard uncertain >= configuration.minimumSwings, 2 * uncertain >= swings.count else { return [] }
        return [Finding(rule: "data.lowConfidence", severity: .info, weight: 1.5, title: "Many swings were hard to read",
                        explanation: "Check which wrist and pocket are chosen in Settings, then calibrate your sensors in your address position.",
                        evidence: "\(uncertain) of \(swings.count) swings were detected with low confidence.", confidence: 0.8)]
    }

    // MARK: Support

    private static func noun(_ club: Club) -> String {
        switch club {
        case .putter: "putts"
        case .chip: "chips"
        case .pitch: "pitches"
        default: "\(club.displayName.lowercased()) swings"
        }
    }

    /// FNV-1a over session and rule, so regenerating insights keeps their identity.
    private static func stableID(_ session: UUID, _ rule: String) -> UUID {
        func hash(_ seed: UInt64) -> UInt64 {
            (session.uuidString + rule).utf8.reduce(seed) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        }
        let a = hash(0xcbf29ce484222325), b = hash(0x84222325cbf29ce4)
        func byte(_ x: UInt64, _ i: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: x >> (8 * i)) }
        return UUID(uuid: (byte(a, 0), byte(a, 1), byte(a, 2), byte(a, 3), byte(a, 4), byte(a, 5),
                           byte(a, 6) & 0x0f | 0x80, byte(a, 7), byte(b, 0) & 0x3f | 0x80, byte(b, 1), byte(b, 2),
                           byte(b, 3), byte(b, 4), byte(b, 5), byte(b, 6), byte(b, 7)))
    }
}

private func ratio(_ x: Double) -> String { MetricKind.tempoRatio.formatted(x) }
private func seconds(_ x: Double) -> String { MetricKind.swingDuration.formatted(x) }
private func degrees(_ x: Double) -> String { MetricKind.hipTurnBackswing.formatted(x) }
private func milliseconds(_ x: TimeInterval) -> String { MetricKind.hipToWristLag.formatted(x * 1000) }
private func rate(_ x: Double) -> String { MetricKind.peakWristAngularVelocity.formatted(x) }
/// A tempo difference, without the ": 1".
private func plainRatio(_ x: Double) -> String { String(format: "%.2f", x) }
private func spread(_ kind: MetricKind, _ x: Double) -> String { kind.unit == .ratio ? plainRatio(x) : kind.formatted(x) }
private func percent(_ x: Double) -> String { String(format: "%.0f%%", x * 100) }

private struct Finding {
    var rule: String
    /// About swing-to-swing variation rather than the average.
    var isSpread = false
    var severity: CoachingInsight.Severity
    var weight: Double
    var title: String
    var explanation: String
    var evidence: String
    var drills: [Drill] = []
    var metric: MetricKind?
    var confidence: Double
}

private struct Series {
    var count: Int
    var mean, deviation, minimum, maximum, confidence: Double
    var standardError: Double { deviation / Double(count).squareRoot() }

    init?(_ values: [(value: Double, confidence: Double)], atLeast needed: Int = 1) {
        guard values.count >= needed, let s = MetricStatistics(values.map(\.value)) else { return nil }
        count = s.count; mean = s.mean; deviation = s.standardDeviation; minimum = s.minimum; maximum = s.maximum
        // Few swings lower confidence: 3 → 0.8, 10+ → 1.
        confidence = values.map(\.confidence).reduce(0, +) / Double(values.count) * min(1, 0.7 + 0.03 * Double(values.count))
    }
}

private extension SessionSpread {
    init(_ s: Series) {
        count = s.count; mean = s.mean; freedom = s.count - 1
        squares = s.deviation * s.deviation * Double(freedom)
    }
}

private extension [SwingRecord] {
    func values(_ kind: MetricKind, minimum: Double) -> [(value: Double, confidence: Double)] {
        compactMap { $0.metric(kind) }.filter { $0.confidence >= minimum && $0.value.isFinite }.map { ($0.value, $0.confidence) }
    }
}

/// The swings under review: one club, no practice swings.
private struct Data {
    var swings: [SwingRecord]
    var minimum: Double
    var stroke: StrokeType
    /// "swings", or which ones when the session had several clubs.
    var noun: String
    var usual: [MetricKind: UsualComparison]

    func values(_ kind: MetricKind) -> [(value: Double, confidence: Double)] { swings.values(kind, minimum: minimum) }

    func series(_ kind: MetricKind, atLeast count: Int) -> Series? { Series(values(kind), atLeast: count) }

    /// Ready to append to evidence; empty without enough history.
    func usualNote(_ kind: MetricKind) -> String {
        guard let r = usual[kind]?.range else { return "" }
        return " Your usual range is \(kind.formatted(r.low)) to \(kind.formatted(r.high))."
    }
}

/// What to say when a metric leaves the golfer's usual range.
private struct UsualRule: Sendable {
    enum Change: String {
        case higher, lower, looser, tighter
        var isSpread: Bool { self == .looser || self == .tighter }
        init?(level: Int) { if level == 0 { return nil }; self = level > 0 ? .higher : .lower }
        init?(spread: Int) { if spread == 0 { return nil }; self = spread > 0 ? .looser : .tighter }
    }
    var metric: MetricKind
    var change: Change
    var severity: CoachingInsight.Severity
    var title: String
    var explanation: String
    var drills: [Drill]
    /// nil = any.
    var strokes: [StrokeType]?

    init(_ metric: MetricKind, _ change: Change, _ severity: CoachingInsight.Severity, _ title: String, _ explanation: String,
         _ drills: [Drill] = [], strokes: [StrokeType]? = nil) {
        self.metric = metric; self.change = change; self.severity = severity; self.title = title
        self.explanation = explanation; self.drills = drills; self.strokes = strokes
    }

    static let long: [StrokeType] = [.full, .pitch]

    static let all: [UsualRule] = [
        .init(.tempoRatio, .lower, .info, "Quicker rhythm than usual", "Your backswing took a smaller share of the swing than it normally does.",
              [.countedTempo, .humOneNote, .metronomePutts]),
        .init(.tempoRatio, .higher, .info, "Slower rhythm than usual", "Your backswing took a larger share of the swing than it normally does.",
              [.brushThrough, .humOneNote, .metronomePutts]),
        .init(.tempoRatio, .looser, .attention, "Your rhythm wandered", "Your timing changed more between swings than it normally does.",
              [.metronomePutts, .sameSwingThree, .humOneNote]),
        .init(.tempoRatio, .tighter, .positive, "Steadier rhythm than usual", "Your timing changed less between swings than it normally does."),
        .init(.backswingDuration, .lower, .info, "Shorter backswing time than usual", "You reached the top sooner than you normally do.",
              [.lowAndSlow, .countedTempo, .feetTogether, .metronomePutts]),
        .init(.backswingDuration, .higher, .info, "Longer backswing time than usual", "You took longer to reach the top than you normally do.",
              [.flowingStart, .metronomePutts]),
        .init(.headPeakRotationAtImpact, .higher, .attention, "Your head turned more than usual", "By estimated impact your head was further from its address angle than it normally is.",
              [.watchTheSpot, .shadowTee, .listenForIt]),
        .init(.headPeakRotationAtImpact, .lower, .positive, "Quieter head than usual", "By estimated impact your head was closer to its address angle than it normally is."),
        .init(.headPitchRange, .higher, .info, "More nodding than usual", "Your head tipped up or down more before impact than it normally does.",
              [.capPeak, .cushion, .listenForIt, .watchTheSpot]),
        .init(.hipTurnBackswing, .lower, .attention, "Less hip turn than usual", "Your hips turned less going back than they normally do. This is an estimate from the phone.",
              [.beltBuckle, .wallTurn], strokes: [.full]),
        .init(.hipTurnBackswing, .higher, .info, "More hip turn than usual", "Your hips turned further going back than they normally do. This is an estimate from the phone.",
              [.quietTurn], strokes: long),
        .init(.hipTurnAtImpact, .lower, .info, "Hips less open at impact than usual", "Your hips had turned less toward the target by estimated impact than they normally have.",
              [.heelPlant, .stepThrough, .pumpTwice, .strikeFreeze], strokes: long),
        .init(.hipTurnAtImpact, .higher, .info, "Hips more open at impact than usual", "Your hips had turned further toward the target by estimated impact than they normally have.", strokes: long),
        .init(.hipTiltRange, .higher, .info, "More hip tilt than usual", "The phone at your hips tipped more during the swing than it normally does. Check that it sits snugly before reading much into this.",
              [.levelBelt, .wallTurn], strokes: [.full]),
        .init(.hipToWristLag, .lower, .attention, "Hips lead by less than usual", "The gap between your hips and your wrist reaching their fastest rotation was smaller than it normally is.",
              [.stepThrough, .heelPlant, .pumpTwice, .leadArm], strokes: long),
        .init(.wristRotationBackswing, .higher, .info, "More forearm roll going back", "Your forearm rolled more on the way to the top than it normally does.", [.toeCheck, .forearmPutts]),
        .init(.wristRotationBackswing, .lower, .info, "Less forearm roll going back", "Your forearm rolled less on the way to the top than it normally does.", [.toeCheck], strokes: long),
        .init(.wristRotationAtImpact, .higher, .info, "Forearm more closed at impact", "Your forearm was rolled further toward the target side at estimated impact than it normally is. This is the forearm, not the clubface.",
              [.toeCheck, .splitHands, .forearmPutts, .trailHand, .leadPutt]),
        .init(.wristRotationAtImpact, .lower, .info, "Forearm more open at impact", "Your forearm was rolled less toward the target side at estimated impact than it normally is. This is the forearm, not the clubface.",
              [.splitHands, .toeCheck, .forearmPutts, .trailHand, .leadPutt]),
        .init(.swingPlaneAngle, .higher, .info, "Steeper hand plane than usual", "Your hands came down on a more upright tilt than they normally do.",
              [.windowCheck, .halfSpeedPath, .buttonsTogether], strokes: [.full, .pitch, .chip]),
        .init(.swingPlaneAngle, .lower, .info, "Flatter hand plane than usual", "Your hands came down on a flatter tilt than they normally do.",
              [.windowCheck, .halfSpeedPath, .buttonsTogether], strokes: [.full, .pitch, .chip]),
        .init(.swingPlaneAngle, .looser, .attention, "Your plane moved around", "The tilt of your downswing changed more between swings than it normally does.",
              [.halfSpeedPath, .windowCheck, .buttonsTogether], strokes: [.full, .pitch, .chip]),
        .init(.swingPlaneAngle, .tighter, .positive, "More repeatable plane than usual", "The tilt of your downswing changed less between swings than it normally does.",
              strokes: [.full, .pitch, .chip]),
        .init(.planeDeviation, .higher, .info, "A less flat path than usual", "Your hands strayed further from a single plane on the way down than they normally do.",
              [.headcoverLane, .halfSpeedPath, .buttonsTogether, .teeGate, .stringLine]),
        .init(.followThroughRotation, .lower, .info, "Shorter follow-through than usual", "Your arms swung less far after estimated impact than they normally do.",
              [.holdFinish, .longThrough, .finishLow, .coinPendulum]),
        .init(.strokeBalance, .lower, .info, "Less through for the same back", "Your stroke was shorter after the ball, relative to the backstroke, than it normally is.",
              [.coinPendulum, .finishLow, .clockHours], strokes: [.pitch, .chip, .putt]),
        .init(.peakWristAngularVelocity, .looser, .info, "Your pace changed more than usual", "Stroke speed differed more than it normally does. That is expected if you played to more distances.",
              [.puttingLadder, .threeLengths, .towelTarget], strokes: [.pitch, .chip, .putt]),
        .init(.peakWristAngularVelocity, .lower, .info, "Slower swing than usual", "Your wrist reached a lower peak rotation rate than it normally does. An easier session would show the same.",
              [.freshStart, .holdFinish], strokes: [.full]),
    ]
}
