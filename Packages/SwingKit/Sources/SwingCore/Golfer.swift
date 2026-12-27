import Foundation

public enum Handedness: String, Codable, Sendable, CaseIterable {
    case right, left
    /// Arm nearest the target at address.
    public var leadWrist: WristSide { self == .right ? .left : .right }
    /// +1 right-handed, -1 left-handed. Multiply vertical-axis rotations by this so that a backswing
    /// turn (clockwise seen from above for right-handers, i.e. negative about +Z) shares one sign.
    public var mirror: Double { self == .right ? 1 : -1 }
}

public enum WristSide: String, Codable, Sendable, CaseIterable { case left, right }
public enum CrownSide: String, Codable, Sendable, CaseIterable { case left, right }

public enum PhonePlacement: String, Codable, Sendable, CaseIterable {
    case leadFrontPocket, trailFrontPocket, waistband
    public var displayName: String {
        switch self {
        case .leadFrontPocket: "Lead front pocket"
        case .trailFrontPocket: "Trail front pocket"
        case .waistband: "Waistband or belt clip"
        }
    }
    /// Fits beside a control at large text sizes.
    public var shortName: String {
        switch self {
        case .leadFrontPocket: "Lead pocket"
        case .trailFrontPocket: "Trail pocket"
        case .waistband: "Waistband"
        }
    }
}

public enum Club: String, Codable, Sendable, CaseIterable, Identifiable {
    case driver, fairwayWood, hybrid, iron, wedge, chip, pitch, putter
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .driver: "Driver"
        case .fairwayWood: "Fairway wood"
        case .hybrid: "Hybrid"
        case .iron: "Iron"
        case .wedge: "Wedge"
        case .chip: "Chipping"
        case .pitch: "Pitching"
        case .putter: "Putting"
        }
    }
    public var stroke: StrokeType {
        switch self {
        case .chip: .chip
        case .pitch: .pitch
        case .putter: .putt
        default: .full
        }
    }
}

public enum StrokeType: String, Codable, Sendable, CaseIterable {
    case full, pitch, chip, putt
    /// Hips move too little in these strokes to tell them from fidgeting, so a phone alone cannot detect them.
    public var needsWristSensor: Bool { self == .chip || self == .putt }
}

/// Golfer-owned targets. Defaults are common starting points, not a claim of an optimal swing.
public struct SwingTargets: Codable, Sendable, Hashable {
    public var tempoRatio: Double
    public var tempoTolerance: Double
    /// Seconds.
    public var backswingDuration: Double
    /// Degrees; nil means no target/warning.
    public var hipTurnDegrees: Double?
    public var maxHeadRotationDegrees: Double?

    public init(tempoRatio: Double, tempoTolerance: Double = 0.3, backswingDuration: Double,
                hipTurnDegrees: Double? = nil, maxHeadRotationDegrees: Double? = nil) {
        self.tempoRatio = tempoRatio
        self.tempoTolerance = tempoTolerance
        self.backswingDuration = backswingDuration
        self.hipTurnDegrees = hipTurnDegrees
        self.maxHeadRotationDegrees = maxHeadRotationDegrees
    }

    public static func defaults(for club: Club) -> SwingTargets {
        switch club.stroke {
        case .full: SwingTargets(tempoRatio: 3, backswingDuration: 0.8, hipTurnDegrees: 45, maxHeadRotationDegrees: 20)
        case .pitch: SwingTargets(tempoRatio: 2, backswingDuration: 0.7, maxHeadRotationDegrees: 15)
        case .chip: SwingTargets(tempoRatio: 2, backswingDuration: 0.55, maxHeadRotationDegrees: 10)
        case .putt: SwingTargets(tempoRatio: 2, backswingDuration: 0.6, maxHeadRotationDegrees: 5)
        }
    }
}

public struct AudioSettings: Codable, Sendable, Hashable {
    public var chimeEnabled = true
    public var speechEnabled = true
    /// Metrics read aloud after each swing, in order.
    public var spokenMetrics: [MetricKind] = [.tempoRatio]
    public var warningsEnabled = false
    /// 0...1
    public var volume = 0.8
    public var hapticsEnabled = true
    /// Listens for a spoken club name before a shot, such as "seven iron". Uses the microphone.
    public var spokenLabelsEnabled = false
    public init() {}
}

public enum MetronomeSound: String, Codable, Sendable, CaseIterable { case tones, wood }

public struct MetronomeSettings: Codable, Sendable, Hashable {
    /// Backswing : downswing.
    public var ratio = 3.0
    /// Seconds from takeaway tone to impact tone.
    public var swingDuration = 1.1
    /// Pause between cycles, seconds.
    public var restDuration = 2.0
    public var hapticsEnabled = false
    public var sound = MetronomeSound.tones
    public init() {}
    public var backswingDuration: Double { swingDuration * ratio / (ratio + 1) }
    public var downswingDuration: Double { swingDuration / (ratio + 1) }
}

public struct UserSettings: Codable, Sendable, Hashable {
    public var hasCompletedOnboarding = false
    public var handedness: Handedness = .right
    /// Turns pixels into inches in camera mode. nil until the golfer enters it.
    public var heightInches: Double?
    public var watchWrist: WristSide = .left
    public var watchCrown: CrownSide = .right
    public var phonePlacement: PhonePlacement = .leadFrontPocket
    /// 0 (strict) ... 1 (sensitive)
    public var detectionSensitivity = 0.5
    public var targets: [Club: SwingTargets] = [:]
    public var audio = AudioSettings()
    public var metronome = MetronomeSettings()
    public var keepRawRecordings = true
    public var saveWorkouts = false
    public var useSimulatedSensors = false
    public var goal: PracticeGoal?
    /// By `StrokeType` raw value.
    public var detectorTuning: [String: DetectorTuning] = [:]
    public init() {}

    public var watchIsOnLeadWrist: Bool { watchWrist == handedness.leadWrist }
    public func targets(for club: Club) -> SwingTargets { targets[club] ?? .defaults(for: club) }
}
