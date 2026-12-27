import Foundation

public enum SwingPhase: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case address, takeaway, backswing, top, transition, downswing, impact, followThrough, finish
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .address: "Address"
        case .takeaway: "Takeaway"
        case .backswing: "Backswing"
        case .top: "Top"
        case .transition: "Transition"
        case .downswing: "Downswing"
        case .impact: "Est. impact"
        case .followThrough: "Follow-through"
        case .finish: "Finish"
        }
    }
}

/// Phase start times on the iPhone clock. Impact is always an estimate from wrist kinematics.
public struct SwingTimeline: Codable, Sendable, Hashable {
    public var address, takeaway, backswing, top, transition, downswing, impact, followThrough, finish: TimeInterval

    public init(address: TimeInterval, takeaway: TimeInterval, backswing: TimeInterval, top: TimeInterval,
                transition: TimeInterval, downswing: TimeInterval, impact: TimeInterval,
                followThrough: TimeInterval, finish: TimeInterval) {
        self.address = address; self.takeaway = takeaway; self.backswing = backswing; self.top = top
        self.transition = transition; self.downswing = downswing; self.impact = impact
        self.followThrough = followThrough; self.finish = finish
    }

    public subscript(phase: SwingPhase) -> TimeInterval {
        switch phase {
        case .address: address
        case .takeaway: takeaway
        case .backswing: backswing
        case .top: top
        case .transition: transition
        case .downswing: downswing
        case .impact: impact
        case .followThrough: followThrough
        case .finish: finish
        }
    }

    public var backswingDuration: TimeInterval { top - takeaway }
    public var downswingDuration: TimeInterval { impact - top }
    public var swingDuration: TimeInterval { impact - takeaway }
    /// nil when the downswing is degenerate.
    public var tempoRatio: Double? { downswingDuration > 0.01 ? backswingDuration / downswingDuration : nil }

    public var isOrdered: Bool {
        let t = SwingPhase.allCases.map { self[$0] }
        return zip(t, t.dropFirst()).allSatisfy { $0 <= $1 }
    }

    public func phase(at time: TimeInterval) -> SwingPhase? {
        guard time >= address, time <= finish else { return nil }
        return SwingPhase.allCases.last { self[$0] <= time }
    }

    public func shifted(by delta: TimeInterval) -> SwingTimeline {
        SwingTimeline(address: address + delta, takeaway: takeaway + delta, backswing: backswing + delta,
                      top: top + delta, transition: transition + delta, downswing: downswing + delta,
                      impact: impact + delta, followThrough: followThrough + delta, finish: finish + delta)
    }
}

/// Detector output, before metrics.
public struct DetectedSwing: Codable, Sendable, Hashable {
    public var source: SensorSource
    public var timeline: SwingTimeline
    public var confidence: Double
    public init(source: SensorSource, timeline: SwingTimeline, confidence: Double) {
        self.source = source; self.timeline = timeline; self.confidence = confidence
    }
}

/// Per-sensor data quality over one swing.
public struct StreamQuality: Codable, Sendable, Hashable, Identifiable {
    public var source: SensorSource
    public var sampleRate: Double
    /// Received / expected samples, 0...1.
    public var completeness: Double
    public var largestGap: TimeInterval
    /// Clock-alignment uncertainty in seconds; 0 when on the iPhone clock.
    public var clockUncertainty: TimeInterval
    public var id: SensorSource { source }
    public init(source: SensorSource, sampleRate: Double, completeness: Double, largestGap: TimeInterval, clockUncertainty: TimeInterval = 0) {
        self.source = source; self.sampleRate = sampleRate; self.completeness = completeness
        self.largestGap = largestGap; self.clockUncertainty = clockUncertainty
    }
}

/// A completed, analyzed swing.
/// Where a ball started compared with the target, as the golfer saw it. Not where it curved to.
public enum StartLine: String, Codable, Sendable, CaseIterable { case left, straight, right }

public struct SwingRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var sessionID: UUID
    /// 1-based position in the session.
    public var index: Int
    public var date: Date
    public var club: Club
    public var timeline: SwingTimeline
    public var metrics: [Metric]
    public var quality: [StreamQuality]
    /// Overall detection + data confidence, 0...1.
    public var confidence: Double
    public var isSimulated: Bool
    /// Golfer-marked rehearsal; excluded from averages.
    public var isPracticeSwing: Bool
    /// The golfer's own words, for example "7 iron".
    public var label: String?
    public var path: PathSketch?
    public var hipTurn: HipTurnCurve?
    /// Marked by the golfer.
    public var startLine: StartLine?

    public init(id: UUID = UUID(), sessionID: UUID, index: Int, date: Date, club: Club, timeline: SwingTimeline,
                metrics: [Metric], quality: [StreamQuality], confidence: Double,
                isSimulated: Bool = false, isPracticeSwing: Bool = false, label: String? = nil, path: PathSketch? = nil, hipTurn: HipTurnCurve? = nil,
                startLine: StartLine? = nil) {
        self.id = id; self.sessionID = sessionID; self.index = index; self.date = date; self.club = club
        self.timeline = timeline; self.metrics = metrics; self.quality = quality
        self.confidence = confidence; self.isSimulated = isSimulated; self.isPracticeSwing = isPracticeSwing
        self.label = label; self.path = path; self.hipTurn = hipTurn; self.startLine = startLine
    }

    public func metric(_ kind: MetricKind) -> Metric? { metrics.first { $0.kind == kind } }
    public func value(_ kind: MetricKind) -> Double? { metric(kind)?.value }
}

public struct SessionRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var startDate: Date
    public var endDate: Date?
    /// Active time, excluding pauses.
    public var activeDuration: TimeInterval
    public var club: Club
    public var swings: [SwingRecord]
    public var sources: [SensorSource]
    public var isSimulated: Bool
    public var insights: [CoachingInsight]
    public var notes: String
    /// Impact times of detections the golfer deleted, so reanalysis does not bring them back.
    public var removedImpacts: [TimeInterval]
    /// Detector decisions and golfer flags, for tuning. nil in sessions recorded before these were kept.
    public var events: [DetectionEvent]?

    public init(id: UUID = UUID(), startDate: Date, endDate: Date? = nil, activeDuration: TimeInterval = 0, club: Club,
                swings: [SwingRecord] = [], sources: [SensorSource] = [], isSimulated: Bool = false,
                insights: [CoachingInsight] = [], notes: String = "", removedImpacts: [TimeInterval] = [], events: [DetectionEvent]? = nil) {
        self.id = id; self.startDate = startDate; self.endDate = endDate; self.activeDuration = activeDuration
        self.club = club; self.swings = swings; self.sources = sources; self.isSimulated = isSimulated
        self.insights = insights; self.notes = notes; self.removedImpacts = removedImpacts
        self.events = events
    }
}

public struct MetricStatistics: Codable, Sendable, Hashable {
    public var count: Int
    public var mean, standardDeviation, minimum, maximum: Double
    /// 0...100; 100 = identical swings. nil below 3 values.
    public var consistency: Double?

    public init?(_ values: [Double]) {
        guard !values.isEmpty else { return nil }
        count = values.count
        let average = values.reduce(0, +) / Double(values.count)
        mean = average
        standardDeviation = values.count > 1
            ? (values.reduce(0) { $0 + ($1 - average) * ($1 - average) } / Double(values.count - 1)).squareRoot() : 0
        minimum = values.min()!
        maximum = values.max()!
        // 100 minus the coefficient of variation in percent.
        consistency = values.count >= 3 && abs(average) > 1e-9
            ? max(0, 100 * (1 - standardDeviation / abs(average))) : nil
    }
}

extension Collection where Element == SwingRecord {
    /// Excludes swings marked as practice swings.
    public func statistics(_ kind: MetricKind) -> MetricStatistics? {
        MetricStatistics(filter { !$0.isPracticeSwing }.compactMap { $0.value(kind) })
    }
}

public struct CoachingInsight: Codable, Sendable, Hashable, Identifiable {
    public enum Severity: String, Codable, Sendable { case positive, info, attention }
    public var id: UUID
    public var ruleID: String
    public var severity: Severity
    public var title: String
    public var explanation: String
    /// The recorded numbers that triggered the rule, human readable.
    public var evidence: String
    public var drill: Drill?
    public var metric: MetricKind?
    public var confidence: Double

    public init(id: UUID = UUID(), ruleID: String, severity: Severity, title: String, explanation: String,
                evidence: String, drill: Drill? = nil, metric: MetricKind? = nil, confidence: Double) {
        self.id = id; self.ruleID = ruleID; self.severity = severity; self.title = title
        self.explanation = explanation; self.evidence = evidence; self.drill = drill
        self.metric = metric; self.confidence = confidence
    }
}

public struct Drill: Codable, Sendable, Hashable {
    public var name: String
    public var steps: [String]
    /// One line on what it trains.
    public var purpose: String?
    /// Metric it aims to change.
    public var metric: MetricKind?
    /// Strokes it suits; nil means any.
    public var strokes: [StrokeType]?
    public init(name: String, steps: [String], purpose: String? = nil, metric: MetricKind? = nil, strokes: [StrokeType]? = nil) {
        self.name = name; self.steps = steps; self.purpose = purpose; self.metric = metric; self.strokes = strokes
    }
}
