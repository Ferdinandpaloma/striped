import Foundation
import SwingCore

/// What counts as enough to say what is normal for a golfer, and as a change from it.
///
/// Limits are statistical starting points. Session averages wander even when nothing has changed, and few
/// sessions say little about how much, so ranges are wide at first and narrow as sessions are added.
public struct UsualConfiguration: Sendable {
    /// Swings with a metric below this confidence are ignored.
    public var minimumConfidence = 0.35
    /// Counted swings a session needs, per metric.
    public var minimumSwings = 5
    public var minimumSessions = 2
    /// Before the coach speaks about a change. Two sessions are enough to show a range, not to judge by it.
    public var minimumSessionsForChange = 3
    public var maximumSessions = 5
    /// Sessions examined to find those, since some lack a sensor or enough good swings.
    public var maximumLookback = 15
    /// 95% two-sided Student t factors for 2, 3, 4 ... earlier sessions. Two sessions really call for 12.7, which
    /// would be too wide to show, so they borrow the factor of three.
    public var rangeFactors = [4.30, 4.30, 3.18, 2.78]
    /// A spread has changed when its logarithm moved by this many standard errors ...
    public var spreadErrors = 2.5
    /// ... and by at least this factor.
    public var minimumSpreadRatio = 1.3
    public init() {}

    /// Differences smaller than this are not worth mentioning, however repeatable the sensor.
    static func resolution(_ kind: MetricKind, average: Double) -> Double {
        switch kind.unit {
        case .ratio: kind == .strokeBalance ? 0.08 : 0.15
        case .seconds: 0.03
        case .degrees: 2
        case .degreesPerSecond: max(5, 0.04 * abs(average))
        case .metersPerSecond: max(0.05, 0.04 * abs(average))
        case .g: max(0.02, 0.1 * abs(average))
        case .score: 3
        case .milliseconds: 10
        }
    }
}

/// One session's swings summarised for one metric. Spread is measured within each club, so that carrying
/// more clubs does not look like less consistency.
struct SessionSpread {
    var count = 0
    var mean = 0.0
    var squares = 0.0
    /// Swings minus clubs.
    var freedom = 0
    var variance: Double { freedom > 0 ? squares / Double(freedom) : 0 }

    /// `stroke` nil accepts any swing in `club`.
    init?(_ swings: [SwingRecord], kind: MetricKind, configuration c: UsualConfiguration) {
        var clubs: [Club: (count: Int, sum: Double, squares: Double)] = [:]
        for swing in swings {
            guard let m = swing.metric(kind), m.confidence >= c.minimumConfidence, m.value.isFinite else { continue }
            var club = clubs[swing.club] ?? (0, 0, 0)
            club.count += 1; club.sum += m.value; club.squares += m.value * m.value
            clubs[swing.club] = club
        }
        for club in clubs.values {
            count += club.count
            mean += club.sum
            squares += max(0, club.squares - club.sum * club.sum / Double(club.count))
        }
        guard count >= c.minimumSwings else { return nil }
        mean /= Double(count)
        freedom = count - clubs.count
    }
}

/// A golfer's usual range for one metric, with what the coach needs to explain a change.
struct UsualComparison {
    var range: UsualRange
    /// Typical swing-to-swing variation in earlier sessions and in the latest one.
    var usualSpread: Double
    var latestSpread: Double?
    /// Latest average outside the range: +1 above, -1 below.
    var levelChange = 0
    /// Swings less alike than usual: +1, more alike: -1.
    var spreadChange = 0
    /// Distance from the usual average in half-widths of the range.
    var distance = 0.0
}

extension CoachingEngine {
    /// `latest` is the newest session with this stroke; the range comes from up to five sessions before it.
    ///
    /// The range is where a session average should fall 19 times out of 20 if nothing changed. `trend` is
    /// - *drifting* when the latest average is outside the range, or its swings are clearly less alike,
    /// - *steadier* when the average is inside and the swings are clearly more alike,
    /// - *same* otherwise.
    ///
    /// Trends compare only the main club of the latest session, because a driver is not a wedge. Without
    /// enough earlier swings with that club there is no trend.
    public func usual(for stroke: StrokeType, sessions: [SessionRecord]) -> [UsualRange] {
        let c = usualConfiguration
        // Sessions without this stroke are skipped until enough are found.
        var recent: [[SwingRecord]] = []
        var isSimulated: Bool?
        for session in sessions.sorted(by: { $0.startDate > $1.startDate }) where recent.count <= c.maximumLookback {
            // Synthetic and real sessions never mix.
            guard session.isSimulated == isSimulated ?? session.isSimulated else { continue }
            let swings = session.swings.filter { !$0.isPracticeSwing && $0.club.stroke == stroke }
            guard !swings.isEmpty, isSimulated == nil || swings.count >= c.minimumSwings else { continue }
            isSimulated = session.isSimulated
            recent.append(swings)
        }
        guard let latest = recent.first else { return [] }
        let earlier = Array(recent.dropFirst())
        let club = Self.mainClub(latest)
        let sameClub = usual(latest: latest.filter { $0.club == club }, earlier: earlier.map { $0.filter { $0.club == club } })
        let all = usual(latest: latest, earlier: earlier)
        return MetricKind.allCases.compactMap { kind in
            guard var range = all[kind]?.range else { return nil }
            range.trend = range.latest == nil ? nil : sameClub[kind]?.range.trend
            return range
        }
    }

    /// Ranges for swings that are already comparable. `earlier` is newest first.
    func usual(latest: [SwingRecord], earlier: [[SwingRecord]]) -> [MetricKind: UsualComparison] {
        let c = usualConfiguration
        var output: [MetricKind: UsualComparison] = [:]
        for kind in MetricKind.allCases {
            let past = earlier.lazy.compactMap { SessionSpread($0, kind: kind, configuration: c) }.prefix(c.maximumSessions)
            let sessions = Array(past)
            guard sessions.count >= c.minimumSessions, let between = MetricStatistics(sessions.map(\.mean)) else { continue }
            let freedom = sessions.reduce(0) { $0 + $1.freedom }
            let within = freedom > 0 ? sessions.reduce(0) { $0 + $1.squares } / Double(freedom) : 0

            // Session averages vary at least as much as chance alone makes averages of this many swings vary.
            let swings = Double(sessions.reduce(0) { $0 + $1.count }) / Double(sessions.count)
            let variance = max(between.standardDeviation * between.standardDeviation, within / swings)
            let factor = c.rangeFactors[min(sessions.count - 2, c.rangeFactors.count - 1)]
            let margin = max(factor * (variance * (1 + 1 / Double(sessions.count))).squareRoot(),
                             UsualConfiguration.resolution(kind, average: between.mean))
            var low = between.mean - margin
            // Quantities that cannot be negative should not show a negative limit.
            if !Self.signed.contains(kind) { low = max(0, low) }
            var found = UsualComparison(range: UsualRange(kind: kind, average: between.mean, low: low, high: between.mean + margin,
                                                          sessionCount: sessions.count),
                                        usualSpread: within.squareRoot())
            if let now = SessionSpread(latest, kind: kind, configuration: c) {
                // A short session has a less certain average.
                let extra = 2 * (within * max(0, 1 / Double(now.count) - 1 / swings)).squareRoot()
                let difference = now.mean - between.mean
                found.latestSpread = now.variance.squareRoot()
                found.distance = abs(difference) / margin
                if abs(difference) > margin + extra { found.levelChange = difference > 0 ? 1 : -1 }
                found.spreadChange = spreadChange(now, variance: within, freedom: freedom)
                found.range.latest = now.mean
                found.range.trend = found.levelChange != 0 || found.spreadChange > 0 ? .drifting
                    : found.spreadChange < 0 ? .steadier : .same
            }
            output[kind] = found
        }
        return output
    }

    private static let signed: Set<MetricKind> = [.wristRotationAtImpact, .hipTurnAtImpact, .hipToWristLag]

    /// +1 when the swings are clearly less alike than before, -1 when clearly more alike, else 0.
    /// The logarithm of a standard deviation from n - 1 degrees of freedom has a standard error of 1 / √(2(n - 1)).
    func spreadChange(_ now: SessionSpread, variance: Double, freedom: Int) -> Int {
        let c = usualConfiguration
        guard now.freedom >= c.minimumSwings - 1, freedom >= c.minimumSwings - 1, variance > 1e-12 else { return 0 }
        let change = 0.5 * log(max(now.variance, 1e-12) / variance)
        let error = (0.5 / Double(now.freedom) + 0.5 / Double(freedom)).squareRoot()
        guard abs(change) > max(c.spreadErrors * error, log(c.minimumSpreadRatio)) else { return 0 }
        return change > 0 ? 1 : -1
    }

    /// The club with the most swings; `preferred` wins a tie.
    static func mainClub(_ swings: [SwingRecord], preferred: Club? = nil) -> Club? {
        let counts = Dictionary(grouping: swings, by: \.club).mapValues(\.count)
        return counts.max { a, b in
            (a.value, a.key == preferred ? 1 : 0, b.key.rawValue) < (b.value, b.key == preferred ? 1 : 0, a.key.rawValue)
        }?.key
    }
}
