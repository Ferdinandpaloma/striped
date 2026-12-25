import Foundation

/// One-Euro filter (Casiez et al., 2012): smooths strongly at rest and follows quickly in fast motion.
public struct OneEuroFilter: Sendable {
    public struct Parameters: Sendable, Hashable {
        /// Hz. Lower removes more jitter at rest.
        public var minimumCutoff = 1.5
        /// Cutoff increase per unit of speed. Tuned for normalized image coordinates, where a downswing
        /// moves the hands by several image heights per second.
        public var speedCoefficient = 8.0
        public var derivativeCutoff = 1.0
        public init() {}
    }

    private let parameters: Parameters
    private var value: Double?
    private var derivative = 0.0
    private var time = 0.0

    public init(parameters: Parameters = .init()) { self.parameters = parameters }

    public mutating func filter(_ input: Double, at timestamp: TimeInterval) -> Double {
        guard let previous = value else {
            value = input
            time = timestamp
            return input
        }
        let dt = timestamp - time
        guard dt > 0 else { return previous }
        let speed = (input - previous) / dt
        derivative += Self.alpha(cutoff: parameters.derivativeCutoff, dt: dt) * (speed - derivative)
        let cutoff = parameters.minimumCutoff + parameters.speedCoefficient * abs(derivative)
        let output = previous + Self.alpha(cutoff: cutoff, dt: dt) * (input - previous)
        value = output
        time = timestamp
        return output
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let r = 2 * .pi * cutoff * dt
        return r / (r + 1)
    }
}

/// Smooths every joint independently and removes joints that are not seen confidently.
public struct PoseSmoother: Sendable {
    private struct Track: Sendable {
        var x, y: OneEuroFilter
        var lastSeen: TimeInterval
    }

    private let configuration: PoseConfiguration
    private let parameters: OneEuroFilter.Parameters
    private var tracks: [PoseJoint: Track] = [:]

    public init(configuration: PoseConfiguration = .init(), parameters: OneEuroFilter.Parameters = .init()) {
        self.configuration = configuration
        self.parameters = parameters
    }

    public mutating func smooth(_ frame: PoseFrame) -> PoseFrame {
        var output = frame
        output.joints = [:]
        for (joint, point) in frame.joints
        where point.confidence >= configuration.minimumConfidence && point.x.isFinite && point.y.isFinite {
            var track = tracks[joint].flatMap { frame.timestamp - $0.lastSeen <= configuration.maximumGap ? $0 : nil }
                ?? Track(x: OneEuroFilter(parameters: parameters), y: OneEuroFilter(parameters: parameters), lastSeen: frame.timestamp)
            output.joints[joint] = PosePoint(x: track.x.filter(point.x, at: frame.timestamp),
                                             y: track.y.filter(point.y, at: frame.timestamp), confidence: point.confidence)
            track.lastSeen = frame.timestamp
            tracks[joint] = track
        }
        return output
    }

    public mutating func reset() { tracks = [:] }
}
