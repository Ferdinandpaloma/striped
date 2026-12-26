import Foundation
import SwingCore

/// What each level of a goal asks for. Later levels ask for a smaller miss, more hits in a set, or both.
///
/// Limits are practice targets chosen to be reachable with the resolution of the sensors. They are not
/// measures of a good swing, and turn and hip lead stop at modest values because more is not better.
public struct GoalConfiguration: Sendable {
    public struct Level: Sendable {
        public var limit: Double
        public var hits: Int
    }

    /// Goals count estimates too, because phone-only tempo never gets much above 0.35.
    public var minimumConfidence = 0.2
    /// "Usual" is the median of up to this many earlier swings with the same club ...
    public var usualSwings = 20
    /// ... and needs at least this many. Until then swings set the usual value and do not count.
    public var minimumUsualSwings = 3

    /// The unit of `limit` depends on the kind; see `requirement`.
    public func levels(_ kind: PracticeGoal.Kind) -> [Level] {
        let limits: [Double] = switch kind {
        // Share of the golfer's usual tempo.
        case .steadyTempo: [0.15, 0.12, 0.10, 0.08, 0.07]
        // Times the golfer's tempo tolerance.
        case .tempoOnTarget, .smoothPutting: [2, 1.6, 1.3, 1, 0.8]
        // Times the head rotation limit.
        case .quietHead: [1.5, 1.25, 1, 0.85, 0.7]
        // Share of the hip turn target.
        case .fullerTurn: [0.6, 0.7, 0.8, 0.9, 1]
        // Milliseconds. The first level already exceeds the usual clock error of a synchronised watch.
        case .hipsFirst: [10, 15, 20, 25, 30]
        // Degrees from the golfer's usual hand plane.
        case .repeatablePlane: [8, 6.5, 5, 4, 3]
        }
        return zip(limits, [6, 7, 7, 8, 8]).map(Level.init)
    }
    public init() {}
}

extension CoachingEngine {
    /// Replays every swing after the goal's start. A full set passes the level or starts again.
    ///
    /// Swings do not count when they are practice swings, when the metric is missing or very uncertain, or when the
    /// goal has no meaning for the stroke: hip turn without a target, hip lead in chips and putts, plane in putts.
    public func progress(for goal: PracticeGoal, sessions: [SessionRecord], settings: UserSettings) -> GoalProgress {
        let c = goalConfiguration, kind = goal.kind.metric, levels = c.levels(goal.kind)
        let needsUsual = goal.kind == .steadyTempo || goal.kind == .repeatablePlane
        struct Item { var date: Date; var index: Int; var club: Club; var value: Double }
        var items: [Item] = []
        var newest: (date: Date, club: Club)?
        for session in sessions {
            // Compact values: sorting whole swings would be slow after hundreds of sessions.
            for swing in session.swings where needsUsual || swing.date > goal.startDate {
                guard !swing.isPracticeSwing, Self.counts(swing.club, toward: goal.kind, settings),
                      let m = swing.metric(kind), m.confidence >= c.minimumConfidence, m.value.isFinite else { continue }
                items.append(Item(date: swing.date, index: swing.index, club: swing.club, value: m.value))
            }
            if Self.counts(session.club, toward: goal.kind, settings), session.startDate > newest?.date ?? .distantPast {
                newest = (session.startDate, session.club)
            }
        }
        items.sort { ($0.date, $0.index) < ($1.date, $1.index) }

        var level = 0, set: [Bool] = [], isComplete = false
        var recent: [Club: [Double]] = [:]
        func usual(_ club: Club) -> Double? {
            guard let values = recent[club], values.count >= c.minimumUsualSwings else { return nil }
            let sorted = values.sorted(), middle = sorted.count / 2
            return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        }
        for item in items {
            if item.date > goal.startDate, !isComplete,
               let test = Self.test(goal.kind, limit: levels[level].limit, targets: settings.targets(for: item.club),
                                    club: item.club, usual: needsUsual ? usual(item.club) : nil) {
                set.append(test.contains(item.value))
                if set.count == GoalProgress.setSize {
                    if set.count(where: { $0 }) >= levels[level].hits {
                        if level + 1 == levels.count { isComplete = true } else { level += 1 }
                    }
                    set = []
                }
            }
            if needsUsual {
                recent[item.club, default: []].append(item.value)
                if recent[item.club]!.count > c.usualSwings { recent[item.club]!.removeFirst() }
            }
        }

        // The wording follows the club in use, which is where the next swing will be judged.
        let club = newest?.club ?? items.last?.club ?? (goal.kind == .smoothPutting ? .putter : .iron)
        let text = Self.requirement(goal.kind, limit: levels[level].limit, targets: settings.targets(for: club), club: club,
                                    usual: needsUsual ? usual(club) : nil)
        return GoalProgress(goal: goal, level: level + 1, isComplete: isComplete, currentSet: set,
                            requiredHits: levels[level].hits, requirement: text)
    }

    private static func counts(_ club: Club, toward kind: PracticeGoal.Kind, _ settings: UserSettings) -> Bool {
        switch kind {
        case .smoothPutting: club.stroke == .putt
        case .fullerTurn: hipTurnTarget(settings.targets(for: club), club) != nil
        case .hipsFirst: !club.stroke.needsWristSensor
        case .repeatablePlane: club.stroke != .putt
        case .steadyTempo, .tempoOnTarget, .quietHead: true
        }
    }

    /// Clearing a target silences its warning, but a goal still needs something to aim at.
    private static func hipTurnTarget(_ targets: SwingTargets, _ club: Club) -> Double? {
        targets.hipTurnDegrees ?? SwingTargets.defaults(for: club).hipTurnDegrees
    }

    private static func headLimit(_ targets: SwingTargets, _ club: Club) -> Double {
        targets.maxHeadRotationDegrees ?? SwingTargets.defaults(for: club).maxHeadRotationDegrees ?? 20
    }

    /// Accepted values. nil when there is nothing to compare with yet.
    private static func test(_ kind: PracticeGoal.Kind, limit: Double, targets: SwingTargets, club: Club,
                             usual: Double?) -> ClosedRange<Double>? {
        func around(_ center: Double, _ margin: Double) -> ClosedRange<Double> { center - abs(margin)...center + abs(margin) }
        return switch kind {
        case .steadyTempo: usual.map { around($0, limit * $0) }
        case .tempoOnTarget, .smoothPutting: around(targets.tempoRatio, limit * targets.tempoTolerance)
        case .quietHead: 0...max(0, limit * headLimit(targets, club))
        case .fullerTurn: hipTurnTarget(targets, club).map { limit * $0...Double.infinity }
        case .hipsFirst: limit...Double.infinity
        case .repeatablePlane: usual.map { around($0, limit) }
        }
    }

    private static func requirement(_ kind: PracticeGoal.Kind, limit: Double, targets: SwingTargets, club: Club,
                                    usual: Double?) -> String {
        func degrees(_ x: Double) -> String { MetricKind.hipTurnBackswing.formatted(x) }
        func margin(_ x: Double) -> String { String(format: "%.2g", x) }
        let ratio = MetricKind.tempoRatio.formatted
        switch kind {
        case .steadyTempo:
            guard let usual else { return "A few swings with this club to find your usual tempo" }
            return "Tempo within \(margin(limit * usual)) of your usual \(ratio(usual))"
        case .tempoOnTarget, .smoothPutting:
            return "Tempo within \(margin(limit * targets.tempoTolerance)) of \(ratio(targets.tempoRatio))"
        case .quietHead:
            return "Head turned no more than \(degrees(limit * headLimit(targets, club))) at impact"
        case .fullerTurn:
            return "Hip turn of at least \(degrees(limit * (hipTurnTarget(targets, club) ?? 0))) going back"
        case .hipsFirst:
            return "Hips fastest at least \(MetricKind.hipToWristLag.formatted(limit)) before the wrist"
        case .repeatablePlane:
            guard let usual else { return "A few swings with this club to find your usual plane" }
            return "Hand plane within \(degrees(limit)) of your usual \(degrees(usual))"
        }
    }
}
