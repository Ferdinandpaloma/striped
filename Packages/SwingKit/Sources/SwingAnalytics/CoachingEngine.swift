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
        public var minimumHistorySessions = 2
        public var maximumInsights = 6
        public init() {}
    }

    public var configuration = Configuration()

    public init() {}

    public func insights(for session: SessionRecord, history: [SessionRecord], settings: UserSettings) -> [CoachingInsight] {
        let real = session.swings.filter { !$0.isPracticeSwing }
        guard let club = mainClub(real, preferred: session.club) else { return [] }
        let data = Data(swings: real.filter { $0.club == club }, minimum: configuration.minimumMetricConfidence)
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
        found += fatigue(data)
        found += progress(data, session: session, history: history, club: club, targets: targets)
        found += dataQuality(real)

        // Attention before information before praise; then by how far outside normal the numbers are,
        // weighted by confidence. Rule ID breaks ties so the order never changes between runs.
        let order: [CoachingInsight.Severity: Int] = [.attention: 0, .info: 1, .positive: 2]
        found.sort {
            let a = (order[$0.severity]!, -$0.weight * $0.confidence, $0.rule)
            let b = (order[$1.severity]!, -$1.weight * $1.confidence, $1.rule)
            return a < b
        }
        return found.prefix(configuration.maximumInsights).map { finding in
            CoachingInsight(id: Self.stableID(session.id, finding.rule), ruleID: finding.rule, severity: finding.severity,
                            title: finding.title, explanation: finding.explanation, evidence: finding.evidence,
                            drill: finding.drill, metric: finding.metric, confidence: min(1, finding.confidence))
        }
    }

    public var drills: [Drill] { [.countedTempo, .brushThrough, .sameSwingThree, .lowAndSlow, .flowingStart, .pauseAtTop, .watchTheSpot, .beltBuckle, .stepThrough, .halfSpeedPath] }

    // MARK: Rules

    private func tempoTarget(_ data: Data, _ targets: SwingTargets) -> [Finding] {
        guard let s = data.series(.tempoRatio, atLeast: configuration.minimumSwings), targets.tempoRatio > 0 else { return [] }
        let difference = s.mean - targets.tempoRatio
        let evidence = "Tempo averaged \(ratio(s.mean)) over \(s.count) swings. Your target is \(ratio(targets.tempoRatio))."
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
                       evidence: evidence, drill: .countedTempo, metric: .tempoRatio, confidence: s.confidence)]
            : [Finding(rule: "tempo.slow", severity: .attention, weight: weight, title: "Swing through with more intent",
                       explanation: "Your backswing is long in time compared with your downswing.",
                       evidence: evidence, drill: .brushThrough, metric: .tempoRatio, confidence: s.confidence)]
    }

    private func tempoConsistency(_ data: Data) -> [Finding] {
        guard let s = data.series(.tempoRatio, atLeast: configuration.minimumSwingsForSpread), s.mean > 0 else { return [] }
        let variation = s.deviation / s.mean
        let evidence = "Tempo ranged from \(ratio(s.minimum)) to \(ratio(s.maximum)) over \(s.count) swings, a typical variation of \(percent(variation))."
        if variation >= configuration.variableTempo {
            return [Finding(rule: "tempo.variable", severity: .attention, weight: 0.8 * variation / configuration.variableTempo,
                            title: "Repeat one tempo",
                            explanation: "The timing of your swing changes noticeably from one swing to the next.",
                            evidence: evidence, drill: .sameSwingThree, metric: .tempoRatio, confidence: s.confidence)]
        }
        guard variation <= configuration.steadyTempo else { return [] }
        return [Finding(rule: "tempo.steady", severity: .positive, weight: 1.2, title: "Repeatable tempo",
                        explanation: "Your swing timing barely changed between swings.",
                        evidence: evidence, metric: .tempoRatio, confidence: s.confidence)]
    }

    private func backswing(_ data: Data, _ targets: SwingTargets) -> [Finding] {
        guard let s = data.series(.backswingDuration, atLeast: configuration.minimumSwings), targets.backswingDuration > 0 else { return [] }
        let relative = s.mean / targets.backswingDuration - 1
        guard abs(relative) > configuration.backswingTolerance,
              abs(s.mean - targets.backswingDuration) > 2 * s.standardError else { return [] }
        let evidence = "Your backswing averaged \(seconds(s.mean)) over \(s.count) swings. Your target is \(seconds(targets.backswingDuration))."
        let weight = 0.9 * abs(relative) / configuration.backswingTolerance
        return relative < 0
            ? [Finding(rule: "backswing.rushed", severity: .attention, weight: weight, title: "Slow the takeaway",
                       explanation: "The club is reaching the top sooner than you planned.",
                       evidence: evidence, drill: .lowAndSlow, metric: .backswingDuration, confidence: s.confidence)]
            : [Finding(rule: "backswing.slow", severity: .info, weight: weight, title: "Keep the backswing moving",
                       explanation: "The club is taking longer to reach the top than you planned.",
                       evidence: evidence, drill: .flowingStart, metric: .backswingDuration, confidence: s.confidence)]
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
                        evidence: "Your downswing was under way \(milliseconds(s.mean)) after the top on average, over \(s.count) swings.",
                        drill: .pauseAtTop, metric: .tempoRatio, confidence: 0.7 * s.confidence)]
    }

    private func head(_ data: Data, _ targets: SwingTargets) -> [Finding] {
        guard let limit = targets.maxHeadRotationDegrees,
              let s = data.series(.headPeakRotationAtImpact, atLeast: configuration.minimumSwings),
              s.mean - s.standardError > limit else { return [] }
        return [Finding(rule: "head.rotation", severity: .attention, weight: s.mean / max(limit, 1),
                        title: "Keep your head quieter through impact",
                        explanation: "Your head has turned away from its address position by the time you reach the ball. This is head rotation, not head position.",
                        evidence: "Head rotation at estimated impact averaged \(degrees(s.mean)) over \(s.count) swings. Your limit is \(degrees(limit)).",
                        drill: .watchTheSpot, metric: .headPeakRotationAtImpact, confidence: s.confidence)]
    }

    private func hips(_ data: Data, _ targets: SwingTargets) -> [Finding] {
        guard let target = targets.hipTurnDegrees, target > 0,
              let s = data.series(.hipTurnBackswing, atLeast: configuration.minimumSwings),
              s.mean + s.standardError < 0.75 * target else { return [] }
        return [Finding(rule: "hip.turn", severity: .attention, weight: 0.7 * target / max(s.mean, target / 4),
                        title: "Turn your hips more going back",
                        explanation: "Your hips are turning less in the backswing than your target. The phone moves with your clothing, so treat this as an estimate.",
                        evidence: "Hip turn averaged \(degrees(s.mean)) over \(s.count) swings. Your target is \(degrees(target)).",
                        drill: .beltBuckle, metric: .hipTurnBackswing, confidence: s.confidence)]
    }

    private func sequence(_ data: Data) -> [Finding] {
        guard let s = data.series(.hipToWristLag, atLeast: configuration.minimumSwingsForSpread) else { return [] }
        // Clock error shifts every swing alike, so averaging does not remove it.
        let clock = data.swings.filter { $0.metric(.hipToWristLag) != nil }.map { swing in
            swing.quality.reduce(0) { $0 + $1.clockUncertainty * $1.clockUncertainty }.squareRoot()
        }.max() ?? 0
        let margin = 1000 * clock + s.standardError
        let evidence = "Hip rotation peaked \(milliseconds(abs(s.mean) / 1000)) \(s.mean >= 0 ? "before" : "after") wrist rotation on average, over \(s.count) swings. Sensor clocks agree to about \(milliseconds(clock))."
        if s.mean < -margin {
            return [Finding(rule: "sequence.wristFirst", severity: .attention, weight: 1.2, title: "Start down with your hips",
                            explanation: "Your wrist reached its fastest rotation before your hips did.",
                            evidence: evidence, drill: .stepThrough, metric: .hipToWristLag, confidence: s.confidence)]
        }
        guard s.mean > margin else { return [] }
        return [Finding(rule: "sequence.hipsFirst", severity: .positive, weight: 0.9, title: "Hips are leading",
                        explanation: "Your hips reach their fastest rotation before your wrist does.",
                        evidence: evidence, metric: .hipToWristLag, confidence: s.confidence)]
    }

    private func plane(_ data: Data) -> [Finding] {
        guard let s = data.series(.swingPlaneAngle, atLeast: configuration.minimumSwingsForSpread),
              s.deviation > configuration.variablePlaneDegrees else { return [] }
        return [Finding(rule: "plane.variable", severity: .attention, weight: 0.7 * s.deviation / configuration.variablePlaneDegrees,
                        title: "Groove one swing path",
                        explanation: "The tilt of your downswing changes from swing to swing.",
                        evidence: "Hand plane angle ranged from \(degrees(s.minimum)) to \(degrees(s.maximum)) over \(s.count) swings, a typical variation of \(degrees(s.deviation)).",
                        drill: .halfSpeedPath, metric: .swingPlaneAngle, confidence: s.confidence)]
    }

    private func fatigue(_ data: Data) -> [Finding] {
        let values = data.values(.peakWristAngularVelocity)
        guard values.count >= configuration.minimumSwingsForFatigue else { return [] }
        let third = values.count / 3
        guard let early = Series(Array(values.prefix(third))), let late = Series(Array(values.suffix(third))), early.mean > 0 else { return [] }
        let drop = 1 - late.mean / early.mean
        let error = hypot(early.standardError, late.standardError)
        guard drop > configuration.fatigueSpeedDrop, early.mean - late.mean > 2 * error else { return [] }
        return [Finding(rule: "session.fatigue", severity: .info, weight: drop / configuration.fatigueSpeedDrop,
                        title: "Your swing slowed during the session",
                        explanation: "Late swings were slower than early ones, which can be a sign of tiredness. A break or a shorter session may help.",
                        evidence: "Peak wrist rotation fell from \(Int(early.mean.rounded()))°/s in the first \(third) swings to \(Int(late.mean.rounded()))°/s in the last \(third), down \(percent(drop)).",
                        metric: .peakWristAngularVelocity, confidence: min(early.confidence, late.confidence))]
    }

    private func progress(_ data: Data, session: SessionRecord, history: [SessionRecord], club: Club,
                          targets: SwingTargets) -> [Finding] {
        let needed = configuration.minimumSwingsForSpread
        guard let now = data.series(.tempoRatio, atLeast: needed) else { return [] }
        // Simulated and real sessions are never compared.
        let past = history.lazy
            .filter { $0.id != session.id && $0.isSimulated == session.isSimulated && $0.startDate < session.startDate }
            .compactMap { record -> Double? in
                let swings = record.swings.filter { !$0.isPracticeSwing && $0.club == club }
                return Data(swings: swings, minimum: configuration.minimumMetricConfidence)
                    .series(.tempoRatio, atLeast: needed)?.mean
            }.prefix(5)
        let means = Array(past)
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
                       evidence: evidence, drill: .countedTempo, metric: .tempoRatio, confidence: now.confidence)]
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

    private func mainClub(_ swings: [SwingRecord], preferred: Club) -> Club? {
        let counts = Dictionary(grouping: swings, by: \.club).mapValues(\.count)
        return counts.max { a, b in
            (a.value, a.key == preferred ? 1 : 0, b.key.rawValue) < (b.value, b.key == preferred ? 1 : 0, a.key.rawValue)
        }?.key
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
private func percent(_ x: Double) -> String { String(format: "%.0f%%", x * 100) }

private struct Finding {
    var rule: String
    var severity: CoachingInsight.Severity
    var weight: Double
    var title: String
    var explanation: String
    var evidence: String
    var drill: Drill?
    var metric: MetricKind?
    var confidence: Double
}

private struct Series {
    var count: Int
    var mean, deviation, minimum, maximum, confidence: Double
    var standardError: Double { deviation / Double(count).squareRoot() }

    init?(_ values: [(value: Double, confidence: Double)]) {
        guard let s = MetricStatistics(values.map(\.value)) else { return nil }
        count = s.count; mean = s.mean; deviation = s.standardDeviation; minimum = s.minimum; maximum = s.maximum
        // Few swings lower confidence: 3 → 0.8, 10+ → 1.
        confidence = values.map(\.confidence).reduce(0, +) / Double(values.count) * min(1, 0.7 + 0.03 * Double(values.count))
    }
}

private struct Data {
    var swings: [SwingRecord]
    var minimum: Double

    func values(_ kind: MetricKind) -> [(value: Double, confidence: Double)] {
        swings.compactMap { $0.metric(kind) }
            .filter { $0.confidence >= minimum && $0.value.isFinite }
            .map { ($0.value, $0.confidence) }
    }

    func series(_ kind: MetricKind, atLeast count: Int) -> Series? {
        let v = values(kind)
        return v.count >= count ? Series(v) : nil
    }
}

private extension Drill {
    static let countedTempo = Drill(name: "Count it out", steps: [
        "Take a mid-length club and stand at address without a ball.",
        "Say \"one, two, three\" evenly as the club goes back, reaching the top on three.",
        "Say \"one\" as the club passes where the ball would be.",
        "Repeat five times, then hit three balls with the same count."])
    static let brushThrough = Drill(name: "Brush and go", steps: [
        "Without a ball, make a normal backswing and brush the grass on the way through.",
        "Listen for the club: the loudest sound should come at or after the ball position.",
        "Make five swings, each reaching a full, balanced finish.",
        "Hit three balls while listening for the same sound."])
    static let sameSwingThree = Drill(name: "Three the same", steps: [
        "Pick one club and one target.",
        "Start the app's metronome at your target tempo and make three swings to it without a ball.",
        "Hit three balls in a row without changing speed.",
        "If tempo on any of the three stands out, begin the set again."])
    static let lowAndSlow = Drill(name: "Low for a foot", steps: [
        "Place a tee about 30 cm behind the ball, just inside your target line.",
        "Start back so the clubhead brushes over the tee before it rises.",
        "Let your chest and arms move away together.",
        "Repeat eight times, hitting a ball on every second swing."])
    static let flowingStart = Drill(name: "Rolling start", steps: [
        "Without a ball, hold the club a little past the ball position, toward the target.",
        "Swing back from there in one motion without stopping at the ball position.",
        "Continue to the top and swing through.",
        "Repeat five times, then keep that flow from a normal address."])
    static let pauseAtTop = Drill(name: "Pause and go", steps: [
        "Swing to the top at half speed.",
        "Hold for a full second and feel the weight on your trail foot.",
        "Move your weight toward the target, then let your arms follow.",
        "Do five with the pause and five where you only imagine it."])
    static let watchTheSpot = Drill(name: "See the spot", steps: [
        "Put a coin or leaf where the ball would be.",
        "Make half swings and keep your eyes on it until your trail shoulder passes under your chin.",
        "Say what you saw before looking up.",
        "Build up to full swings over ten repetitions."])
    static let beltBuckle = Drill(name: "Turn the buckle", steps: [
        "Cross your arms over your chest and take your address posture.",
        "Turn until your belt buckle points well away from the target, with your trail knee softly bent.",
        "Turn back through until the buckle faces the target.",
        "Repeat ten times slowly, then swing a club with the same turn. Stop if your back or hips hurt."])
    static let stepThrough = Drill(name: "Step into it", steps: [
        "Without a ball, stand with your feet together and the club at address.",
        "Swing back, and as the club nears the top step your lead foot toward the target.",
        "Let the step pull your hips around before your arms swing down.",
        "Repeat eight times, then hit balls from a normal stance with the same feeling."])
    static let halfSpeedPath = Drill(name: "Half-speed path", steps: [
        "Lay a spare club on the ground along your target line, clear of your swing.",
        "Make five half-speed swings, matching the same path back and through.",
        "Check that your hands finish at the same height each time.",
        "Add speed only while the path stays the same."])
}
