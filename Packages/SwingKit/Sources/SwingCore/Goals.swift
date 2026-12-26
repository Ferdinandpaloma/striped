import Foundation

/// A few points of an estimated hand path for glances: Live Activity, watch, lists.
/// Unitless, drawn in the swing plane, x toward the target and y up. Shape only, never a measured position.
public struct PathSketch: Codable, Sendable, Hashable {
    public static let maximumPoints = 32
    public var x: [Float]
    public var y: [Float]
    /// Index of the top of the backswing and of estimated impact.
    public var top: Int
    public var impact: Int
    public init?(x: [Float], y: [Float], top: Int, impact: Int) {
        guard x.count == y.count, x.count >= 4, x.count <= Self.maximumPoints, 0 <= top, top < impact, impact < x.count,
              (x + y).allSatisfy(\.isFinite) else { return nil }
        self.x = x; self.y = y; self.top = top; self.impact = impact
    }
}

/// Hip turn from takeaway to estimated impact at even time steps, for replaying a swing. Degrees from address,
/// positive toward the target.
public struct HipTurnCurve: Codable, Sendable, Hashable {
    public static let pointCount = 32
    public var degrees: [Float]
    public init?(degrees: [Float]) {
        guard degrees.count == Self.pointCount, degrees.allSatisfy({ $0.isFinite && abs($0) <= 360 }) else { return nil }
        self.degrees = degrees
    }
    /// `progress` runs from 0 at takeaway to 1 at impact.
    public func value(at progress: Double) -> Double {
        let place = min(1, max(0, progress)) * Double(degrees.count - 1), i = min(Int(place), degrees.count - 2)
        return Double(degrees[i]) + (Double(degrees[i + 1]) - Double(degrees[i])) * (place - Double(i))
    }
}

/// Something the golfer chooses to work on. Progress is always recomputed from recorded swings.
public struct PracticeGoal: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Identifiable {
        case steadyTempo, tempoOnTarget, quietHead, fullerTurn, hipsFirst, repeatablePlane, smoothPutting
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .steadyTempo: "Steadier rhythm"
            case .tempoOnTarget: "Hit my tempo"
            case .quietHead: "Quieter head"
            case .fullerTurn: "Fuller hip turn"
            case .hipsFirst: "Lead with the hips"
            case .repeatablePlane: "Repeat one plane"
            case .smoothPutting: "Smoother putting"
            }
        }
        /// Swings without this metric do not count toward the goal.
        public var metric: MetricKind {
            switch self {
            case .steadyTempo, .tempoOnTarget, .smoothPutting: .tempoRatio
            case .quietHead: .headPeakRotationAtImpact
            case .fullerTurn: .hipTurnBackswing
            case .hipsFirst: .hipToWristLag
            case .repeatablePlane: .swingPlaneAngle
            }
        }
    }
    public var kind: Kind
    public var startDate: Date
    public init(kind: Kind, startDate: Date) { self.kind = kind; self.startDate = startDate }
}

/// Swings count in sets of ten. A set that meets the level's requirement passes the level.
public struct GoalProgress: Codable, Sendable, Hashable {
    public static let setSize = 10
    public static let highestLevel = 5
    public var goal: PracticeGoal
    /// 1-based level being worked on.
    public var level: Int
    /// All levels passed.
    public var isComplete: Bool
    /// Result of each swing in the unfinished set, oldest first.
    public var currentSet: [Bool]
    /// Hits needed in a set to pass this level.
    public var requiredHits: Int
    /// What a swing must do to count at this level, for example "Tempo within 0.3 of 3.0 : 1".
    public var requirement: String
    public init(goal: PracticeGoal, level: Int, isComplete: Bool, currentSet: [Bool], requiredHits: Int, requirement: String) {
        self.goal = goal; self.level = level; self.isComplete = isComplete; self.currentSet = currentSet
        self.requiredHits = requiredHits; self.requirement = requirement
    }
    public var hits: Int { currentSet.count { $0 } }
}

/// What is normal for this golfer: session averages from recent sessions with the same kind of stroke.
public struct UsualRange: Codable, Sendable, Hashable, Identifiable {
    public enum Trend: String, Codable, Sendable { case same, steadier, drifting }
    public var kind: MetricKind
    public var average: Double
    public var low: Double
    public var high: Double
    public var sessionCount: Int
    /// Latest session compared with the ones before it. nil without a session to compare.
    public var latest: Double?
    public var trend: Trend?
    public var id: MetricKind { kind }
    public init(kind: MetricKind, average: Double, low: Double, high: Double, sessionCount: Int, latest: Double? = nil, trend: Trend? = nil) {
        self.kind = kind; self.average = average; self.low = low; self.high = high
        self.sessionCount = sessionCount; self.latest = latest; self.trend = trend
    }
}
