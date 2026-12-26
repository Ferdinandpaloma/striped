import Foundation

public struct WatchSessionConfig: Codable, Sendable, Hashable {
    public var sessionID: UUID
    public var startDate: Date
    public var club: Club
    public var handedness: Handedness
    public var watchWrist: WristSide
    public var watchCrown: CrownSide
    public var detectionSensitivity: Double
    /// Targets for `club`.
    public var targets: SwingTargets
    /// Targets for every club, so the watch can switch clubs or start a session by itself.
    public var clubTargets: [Club: SwingTargets]
    public var hapticsEnabled: Bool
    public var saveWorkout: Bool
    /// A few seconds of stillness: no swing counting, haptics, workout record or later backfill.
    public var isCalibration: Bool
    /// By `StrokeType` raw value. nil from an older iPhone app.
    public var detectorTuning: [String: DetectorTuning]?
    public var goalTitle: String?

    public init(sessionID: UUID, startDate: Date, club: Club, settings: UserSettings, isCalibration: Bool = false) {
        self.sessionID = sessionID
        self.startDate = startDate
        self.club = club
        handedness = settings.handedness
        watchWrist = settings.watchWrist
        watchCrown = settings.watchCrown
        detectionSensitivity = settings.detectionSensitivity
        targets = settings.targets(for: club)
        clubTargets = Dictionary(uniqueKeysWithValues: Club.allCases.map { ($0, settings.targets(for: $0)) })
        hapticsEnabled = settings.audio.hapticsEnabled
        saveWorkout = settings.saveWorkouts && !isCalibration
        self.isCalibration = isCalibration
        detectorTuning = settings.detectorTuning
        goalTitle = settings.goal?.kind.title
    }

    /// The same session continued with another club.
    public func with(club: Club) -> WatchSessionConfig {
        var copy = self
        copy.club = club
        copy.targets = clubTargets[club] ?? .defaults(for: club)
        return copy
    }
}

public struct WatchStatus: Codable, Sendable, Hashable {
    public enum Phase: String, Codable, Sendable { case idle, recording, paused }
    public var phase: Phase
    public var sessionID: UUID?
    public var sampleRate: Double
    public var batteryLevel: Double?
    /// Batches recorded but not yet delivered.
    public var pendingBatches: Int
    /// Club the live preview is tuned for; lets the iPhone notice a lost club change.
    public var club: Club?
    /// Marketing version of the watch app, to spot a mismatch. nil from an older watch app.
    public var appVersion: String?
    public init(phase: Phase, sessionID: UUID? = nil, sampleRate: Double = 0, batteryLevel: Double? = nil, pendingBatches: Int = 0,
                club: Club? = nil, appVersion: String? = nil) {
        self.phase = phase; self.sessionID = sessionID; self.sampleRate = sampleRate
        self.batteryLevel = batteryLevel; self.pendingBatches = pendingBatches; self.club = club
        self.appVersion = appVersion
    }
}

public struct SwingSummary: Codable, Sendable, Hashable {
    public var count: Int
    public var tempoRatio: Double?
    public var isOnTarget: Bool?
    public var path: PathSketch?
    public var goal: GoalProgress?
    public init(count: Int, tempoRatio: Double?, isOnTarget: Bool?, path: PathSketch? = nil, goal: GoalProgress? = nil) {
        self.count = count; self.tempoRatio = tempoRatio; self.isOnTarget = isOnTarget; self.path = path; self.goal = goal
    }
}

/// Everything sent over WatchConnectivity except motion batches, which use `MotionCodec`.
///
/// Transport rules: `LinkEnvelope.encode` for `sendMessageData`. Batches go by `sendMessageData` when
/// reachable, and by `transferFile` (concatenated `MotionCodec` data) otherwise. The latest config also goes
/// into the application context. The iPhone's analysis is authoritative; the watch's count is a live preview.
public enum LinkMessage: Codable, Sendable, Hashable {
    /// Either side may start; the receiver adopts the config, including its session ID.
    case start(WatchSessionConfig)
    case pause(UUID)
    case resume(UUID)
    case stop(UUID)
    /// iPhone → watch: later swings in this session use another club.
    case club(UUID, Club)
    /// Watch → iPhone.
    case status(WatchStatus)
    /// iPhone → watch, monotonic iPhone send time.
    case clockPing(id: UInt32, phoneTime: TimeInterval)
    /// Watch → iPhone, echoing `phoneTime`, with the watch monotonic time.
    case clockPong(id: UInt32, phoneTime: TimeInterval, watchTime: TimeInterval)
    /// iPhone → watch, authoritative result for display and haptics.
    case swing(SwingSummary)
    /// Watch → iPhone: the golfer made a swing that was not counted. Time on the watch's motion clock.
    case missedSwing(UUID, watchTime: TimeInterval)
}

public enum LinkEnvelope: Sendable {
    case message(LinkMessage)
    case batch(MotionBatch)

    public func encode() throws -> Data {
        switch self {
        case .message(let m): try Data([0]) + JSONEncoder().encode(m)
        case .batch(let b): try Data([1]) + MotionCodec.encode(b)
        }
    }

    public static func decode(_ data: Data) throws -> LinkEnvelope {
        switch data.first {
        case 0: .message(try JSONDecoder().decode(LinkMessage.self, from: Data(data.dropFirst())))
        case 1: .batch(try MotionCodec.decode(Data(data.dropFirst())))
        default: throw SwingError.corruptData("Unknown watch message.")
        }
    }
}
