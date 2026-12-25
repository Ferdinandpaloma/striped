import Foundation
import Observation
import simd
import SwingCore

struct MotionPoint: Sendable, Hashable, Identifiable {
    /// Seconds from takeaway.
    let time: Double
    let value: Double
    var id: Double { time }
}

/// Hand direction seen face-on, estimated from forearm orientation. Unit circle around the shoulder.
struct HandPoint: Sendable, Hashable {
    let time: Double
    let x: Double
    let y: Double
}

/// Chart-ready motion for one swing. Built off the main actor and downsampled.
struct SwingMotion: Sendable {
    var timeline: SwingTimeline
    /// °/s, all axes combined.
    var wrist: [MotionPoint] = []
    /// Degrees turned from address, any direction.
    var head: [MotionPoint] = []
    /// Signed left/right head turn, positive counter-clockwise from above.
    var headYaw: [MotionPoint] = []
    /// Degrees from address; positive is away from the target.
    var hip: [MotionPoint] = []
    var hands: [HandPoint] = []

    var isEmpty: Bool { wrist.isEmpty && head.isEmpty && hip.isEmpty }
    /// Takeaway-relative span shown on every chart.
    var span: ClosedRange<Double> { (timeline.address - timeline.takeaway)...max(0.1, timeline.finish - timeline.takeaway) }
    func relative(_ phase: SwingPhase) -> Double { timeline[phase] - timeline.takeaway }

    static let maximumPoints = 160
    private static let degrees = 180 / Double.pi

    /// Nonisolated, so parsing and reduction never run on the main actor.
    nonisolated static func load(_ swing: SwingRecord, store: any SessionStoring, settings: UserSettings) async throws -> SwingMotion {
        let t = swing.timeline
        let capture = try await store.rawCapture(sessionID: swing.sessionID).clipped(to: t.address...max(t.address, t.finish))
        try Task.checkCancellation()
        return build(timeline: t, capture: capture, settings: settings)
    }

    static func build(timeline: SwingTimeline, capture: MotionCapture, settings: UserSettings) -> SwingMotion {
        var motion = SwingMotion(timeline: timeline)
        let zero = timeline.takeaway
        let up = Vector3(0, 0, 1)

        let arm = [SensorSource.watch, .externalLeadArm, .externalTrailArm].first { !capture[$0].isEmpty }
        if let arm {
            let samples = capture[arm]
            motion.wrist = reduce(samples.map { MotionPoint(time: $0.timestamp - zero, value: $0.rotationRateMagnitude * degrees) })
            // Only the watch has a known mounting: its X axis runs along the forearm.
            if arm == .watch { motion.hands = handPath(samples, zero: zero, settings: settings) }
        }
        let head = capture[.headphones]
        if let first = head.first {
            motion.head = reduce(head.map { MotionPoint(time: $0.timestamp - zero, value: $0.attitude.angle(to: first.attitude) * degrees) })
            motion.headYaw = reduce(turn(head, about: up, zero: zero, sign: 1))
        }
        let hip = capture[.phone]
        // A right-hander's backswing turn is negative about +Z.
        if !hip.isEmpty { motion.hip = reduce(turn(hip, about: up, zero: zero, sign: -settings.handedness.mirror)) }
        return motion
    }

    /// Unwrapped rotation from the first sample about a reference-frame axis, degrees.
    private static func turn(_ samples: [MotionSample], about axis: Vector3, zero: Double, sign: Double) -> [MotionPoint] {
        guard let first = samples.first else { return [] }
        let base = first.attitude.inverse
        var previous = 0.0, offset = 0.0
        return samples.map { sample in
            let angle = (sample.attitude * base).twist(about: axis)
            if angle - previous > .pi { offset -= 2 * .pi } else if angle - previous < -.pi { offset += 2 * .pi }
            previous = angle
            return MotionPoint(time: sample.timestamp - zero, value: sign * (angle + offset) * degrees)
        }
    }

    private static func handPath(_ samples: [MotionSample], zero: Double, settings: UserSettings) -> [HandPoint] {
        guard let first = samples.first else { return [] }
        let crownFacesHand = (settings.watchWrist == .left) == (settings.watchCrown == .right)
        let towardHand = Vector3(crownFacesHand ? 1 : -1, 0, 0)
        let address = first.attitude.act(towardHand)
        let facing = Vector3(address.x, address.y, 0)
        // Arms hanging straight down give no facing direction, so no honest picture either.
        guard simd_length(facing) > 0.1 else { return [] }
        // The golfer's left is the viewer's right.
        let across = simd_normalize(simd_cross(Vector3(0, 0, 1), facing))
        let stride = max(1, samples.count / maximumPoints)
        return samples.enumerated().filter { $0.offset % stride == 0 }.map { _, sample in
            let direction = sample.attitude.act(towardHand)
            return HandPoint(time: sample.timestamp - zero, x: simd_dot(direction, across), y: direction.z)
        }
    }

    /// Keeps each bucket's extremes so peaks survive downsampling.
    static func reduce(_ points: [MotionPoint]) -> [MotionPoint] {
        guard points.count > maximumPoints else { return points }
        let size = Int((Double(points.count) / Double(maximumPoints / 2)).rounded(.up))
        return stride(from: 0, to: points.count, by: size).flatMap { start -> [MotionPoint] in
            let bucket = points[start..<min(start + size, points.count)]
            guard let low = bucket.min(by: { $0.value < $1.value }), let high = bucket.max(by: { $0.value < $1.value }) else { return [] }
            if low.time == high.time { return [low] }
            return low.time < high.time ? [low, high] : [high, low]
        }
    }
}

extension [MotionPoint] {
    /// Linear interpolation; nil outside the recorded range.
    func value(at time: Double) -> Double? {
        guard let first, let last, time >= first.time - 0.05, time <= last.time + 0.05 else { return nil }
        var low = 0, high = count - 1
        while low < high { let mid = (low + high) / 2; if self[mid].time < time { low = mid + 1 } else { high = mid } }
        guard low > 0 else { return self[0].value }
        let a = self[low - 1], b = self[low]
        guard b.time > a.time else { return b.value }
        return a.value + (b.value - a.value) * Swift.min(1, Swift.max(0, (time - a.time) / (b.time - a.time)))
    }
    func peak(in range: ClosedRange<Double>) -> Double? { filter { range.contains($0.time) }.map(\.value).max() }
}

/// Shared scrub position. Only views that draw the playhead observe `time`, so charts are not rebuilt per frame.
@MainActor @Observable
final class Playhead {
    var time: Double
    private(set) var isPlaying = false
    @ObservationIgnored private var task: Task<Void, Never>?

    init(time: Double = 0) { self.time = time }

    /// Quarter speed.
    func toggle(over span: ClosedRange<Double>) {
        if isPlaying { stop(); return }
        if time >= span.upperBound - 0.01 { time = span.lowerBound }
        isPlaying = true
        task = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                time = min(span.upperBound, time + (now - last) / .seconds(1) * 0.25)
                last = now
                if time >= span.upperBound { stop() }
            }
        }
    }
    func stop() { task?.cancel(); task = nil; isPlaying = false }
}
