import Foundation
import simd
import SwingCore

public enum SessionElement: Sendable, Hashable {
    /// Motionless at address.
    case still(Double)
    case swing(SwingShape)
    /// Uses `typicalDuration`.
    case distractor(Distractor)
    case timedDistractor(Distractor, duration: Double)

    public var duration: Double {
        switch self {
        case .still(let d): max(0, d)
        case .swing(let shape): shape.totalDuration
        case .distractor(let kind): kind.typicalDuration
        case .timedDistractor(_, let d): max(0, d)
        }
    }

    func state(at t: Double, seed: UInt64) -> BodyState {
        switch self {
        case .still: BodyState()
        case .swing(let shape): shape.state(at: t)
        case .distractor(let kind): kind.state(at: t, duration: duration, seed: seed)
        case .timedDistractor(let kind, let d): kind.state(at: t, duration: d, seed: seed)
        }
    }
}

/// Elements laid end to end. Still at address outside its range.
struct MotionScript: Sendable {
    struct Placed: Sendable { var element: SessionElement; var start: Double; var seed: UInt64; var end: Double { start + element.duration } }
    private(set) var placed: [Placed] = []
    var end: Double { placed.last?.end ?? 0 }

    mutating func append(_ element: SessionElement, seed: UInt64) {
        placed.append(Placed(element: element, start: end, seed: seed))
    }

    /// Replaces everything after `time` with stillness until `resume`.
    mutating func interrupt(at time: Double, until resume: Double) {
        placed.removeAll { $0.start >= time }
        if let last = placed.last, last.end > time { placed.removeLast() }
        append(.still(resume - end), seed: 0)
    }

    /// Drops elements that ended before `time`, keeping at least one.
    mutating func forget(before time: Double) {
        while placed.count > 1, placed[0].end < time { placed.removeFirst() }
    }

    func state(at t: Double) -> BodyState {
        guard let p = placed.last(where: { $0.start <= t }), t <= p.end else { return BodyState() }
        return p.element.state(at: t - p.start, seed: p.seed)
    }
}

/// Ground truth for one generated swing.
public struct GroundTruthSwing: Sendable, Hashable {
    public var shape: SwingShape
    public var timeline: SwingTimeline
    /// Values an ideal analyzer would report, in `MetricKind.unit`. Head metrics cover takeaway to impact.
    /// Kinds whose definition is up to the analyzer are absent.
    public var expected: [MetricKind: Double]
}

/// A deterministic recording with everything that happened in it.
public struct SimulatedRecording: Sendable {
    public struct Activity: Sendable, Hashable {
        public var kind: Distractor
        public var range: ClosedRange<TimeInterval>
    }
    public var capture: MotionCapture
    public var swings: [GroundTruthSwing]
    public var distractors: [Activity]
    public var range: ClosedRange<TimeInterval>
}

/// Concatenates swings and distractors into one recording.
public struct SimulatedSession: Sendable, Hashable {
    public var rig: SensorRig
    public var elements: [SessionElement]
    /// Timestamp of the first sample.
    public var startTime: TimeInterval

    public init(rig: SensorRig = SensorRig(), elements: [SessionElement], startTime: TimeInterval = 1_000) {
        self.rig = rig; self.elements = elements; self.startTime = startTime
    }

    /// `count` varied swings with distractors in between.
    public static func range(club: Club, swings count: Int, rig: SensorRig = SensorRig(),
                             distractors: [Distractor] = Distractor.allCases) -> SimulatedSession {
        var random = SeededGenerator(seed: rig.seed ^ 0x5E55)
        var elements: [SessionElement] = [.still(2)]
        for i in 0..<count {
            elements.append(.swing(SwingShape(club: club).varied(using: &random)))
            elements.append(.still(0.5))
            if !distractors.isEmpty { elements += [.distractor(distractors[i % distractors.count]), .still(0.5)] }
        }
        return SimulatedSession(rig: rig, elements: elements)
    }

    public func generate() -> SimulatedRecording {
        var script = MotionScript(), seeds = SeededGenerator(seed: rig.seed ^ 0xD157)
        for element in elements { script.append(element, seed: seeds.next()) }
        var streams: [SensorSource: [MotionSample]] = [:]
        for source in rig.sources {
            let rate = rig.sampleRate(for: source)
            streams[source] = (0...Int(script.end * rate)).map { i in
                var sample = rig.sample(source, index: i, at: Double(i) / rate, state: script.state)
                sample.timestamp += startTime
                return sample
            }
        }
        var swings: [GroundTruthSwing] = [], distractors: [SimulatedRecording.Activity] = []
        for p in script.placed {
            switch p.element {
            case .still: break
            case .swing(let shape):
                swings.append(GroundTruthSwing(shape: shape, timeline: shape.timeline(start: startTime + p.start),
                                               expected: Self.expected(shape, rig: rig)))
            case .distractor(let kind), .timedDistractor(let kind, _):
                distractors.append(.init(kind: kind, range: (startTime + p.start)...(startTime + p.end)))
            }
        }
        return SimulatedRecording(capture: MotionCapture(streams: streams), swings: swings, distractors: distractors,
                                  range: startTime...(startTime + script.end))
    }

    /// Evaluates the noise-free model at 1 kHz.
    private static func expected(_ shape: SwingShape, rig: SensorRig) -> [MetricKind: Double] {
        let clean = rig.noiseless, line = shape.timeline(), h = 1e-3
        let times = Array(stride(from: line.takeaway, through: line.finish, by: h))
        let wrist = times.map { clean.idealSample(.watch, at: $0, state: shape.state) }
        let hip = times.map { clean.idealSample(.phone, at: $0, state: shape.state) }
        let speeds = times.map { t in
            simd_distance(clean.pose(.watch, shape.state(at: t + h)).position,
                          clean.pose(.watch, shape.state(at: t - h)).position) / (2 * h)
        }
        let untilImpact = times.filter { $0 <= line.impact }
        let head = untilImpact.map { shape.state(at: $0) }
        func range(_ values: [Double]) -> Double { ((values.max() ?? 0) - (values.min() ?? 0)).degrees }
        func peak(_ samples: [MotionSample]) -> (time: Double, value: Double) {
            let i = samples.indices.max { samples[$0].rotationRateMagnitude < samples[$1].rotationRateMagnitude }!
            return (times[i], samples[i].rotationRateMagnitude.degrees)
        }
        let wristPeak = peak(wrist), hipPeak = peak(hip)
        let hipYaw = head.map(\.hipYaw)
        var values: [MetricKind: Double] = [
            .backswingDuration: line.backswingDuration, .downswingDuration: line.downswingDuration,
            .swingDuration: line.swingDuration,
            .peakWristAngularVelocity: wristPeak.value,
            .wristRotationBackswing: shape.forearmRoll, .wristRotationDownswing: shape.forearmRoll,
            .peakWristSpeed: speeds.max() ?? 0,
            .peakWristAcceleration: wrist.map(\.accelerationMagnitude).max() ?? 0,
            .swingPlaneAngle: shape.planeAngle,
            .headYawRange: range(head.map(\.headYaw)), .headPitchRange: range(head.map(\.headPitch)),
            .headRollRange: range(head.map(\.headRoll)),
            .headPeakAngularVelocity: untilImpact.map {
                clean.idealSample(.headphones, at: $0, state: shape.state).rotationRateMagnitude.degrees
            }.max() ?? 0,
            .hipTurnBackswing: -(hipYaw.min() ?? 0).degrees,
            .hipTurnDownswing: ((hipYaw.last ?? 0) - (hipYaw.min() ?? 0)).degrees,
            .hipPeakAngularVelocity: hipPeak.value,
            .hipToWristLag: (wristPeak.time - hipPeak.time) * 1000,
        ]
        values[.tempoRatio] = line.tempoRatio
        return values
    }
}

/// One swing with stillness around it.
public struct SwingScenario: Sendable, Hashable {
    public var club: Club
    public var shape: SwingShape
    public var rig: SensorRig
    /// Stillness before the address hold and after recovery.
    public var padding = 1.0
    public var startTime: TimeInterval = 1_000

    public init(club: Club = .iron, hand: Handedness = .right, watchWrist: WristSide? = nil, seed: UInt64 = 1) {
        self.init(club: club, rig: SensorRig(hand: hand, watchWrist: watchWrist, seed: seed))
    }

    public init(club: Club, rig: SensorRig) {
        self.club = club; self.rig = rig
        shape = SwingShape(club: club)
    }

    public struct Result: Sendable {
        public var capture: MotionCapture
        public var truth: GroundTruthSwing
        public var timeline: SwingTimeline { truth.timeline }
    }

    public func generate() -> Result {
        let recording = SimulatedSession(rig: rig, elements: [.still(padding), .swing(shape), .still(padding)],
                                         startTime: startTime).generate()
        return Result(capture: recording.capture, truth: recording.swings[0])
    }
}
