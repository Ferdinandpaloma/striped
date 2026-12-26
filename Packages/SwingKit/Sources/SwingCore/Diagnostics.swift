import Foundation

/// What the detector or the golfer decided about one movement. Kept with the session and exported for tuning.
public struct DetectionEvent: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case detected
        /// Swing-like movement that failed a check; see `reason`.
        case rejected
        /// The golfer says a swing was missed around this time.
        case flaggedMissed
        /// The golfer says this detection was not a swing.
        case flaggedFalse
    }
    public var id: UUID
    /// iPhone clock, seconds; matches raw sample timestamps.
    public var time: TimeInterval
    public var source: SensorSource?
    public var kind: Kind
    /// Short, stable name of the failed check, for example "tempoRatio".
    public var reason: String?
    /// The value that was checked and its limit, when there is one, in the detector's units:
    /// rad/s, rad, s, g or a plain ratio. Convert before showing them.
    public var value: Double?
    public var limit: Double?
    public init(id: UUID = UUID(), time: TimeInterval, source: SensorSource?, kind: Kind, reason: String? = nil,
                value: Double? = nil, limit: Double? = nil) {
        self.id = id; self.time = time; self.source = source; self.kind = kind
        self.reason = reason; self.value = value; self.limit = limit
    }
}

/// Golfer- or developer-adjusted detector limits for one stroke. nil keeps the built-in value.
public struct DetectorTuning: Codable, Sendable, Hashable {
    /// Multiplies the smallest accepted downswing rate and backswing rotation.
    public var peakRateScale: Double?
    public var backswingRotationScale: Double?
    public var minimumPeakRatio: Double?
    public var minimumPlanarity: Double?
    public var maximumSettleFraction: Double?
    public var maximumAddressRateFraction: Double?
    public init() {}
    public var isDefault: Bool { self == DetectorTuning() }
}

/// Reception figures for one sensor in the current session.
public struct StreamDiagnostics: Sendable, Hashable, Identifiable {
    public var source: SensorSource
    public var sampleCount = 0
    public var batchCount = 0
    /// Samples that should have arrived, judged by gaps longer than 2.5 sample intervals.
    public var missingSamples = 0
    /// Repeated or late samples.
    public var outOfOrderSamples = 0
    public var largestGap: TimeInterval = 0
    /// Over the last few seconds, Hz.
    public var sampleRate: Double?
    /// iPhone clock.
    public var lastSampleTime: TimeInterval?
    /// Arrival minus the newest sample's time.
    public var latency: TimeInterval?
    public var clockOffset: ClockOffset?
    public var id: SensorSource { source }
    public init(source: SensorSource) { self.source = source }
}

/// One line of source-specific detail, such as "Reachable: Yes".
public struct DiagnosticItem: Sendable, Hashable, Identifiable {
    public var label: String
    public var value: String
    public var id: String { label }
    public init(_ label: String, _ value: String) { self.label = label; self.value = value }
}
