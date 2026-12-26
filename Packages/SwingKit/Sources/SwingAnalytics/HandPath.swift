import Foundation
import simd
import SwingCore

/// One point of an estimated hand path, for drawing only.
///
/// Metres from the lead shoulder. +Z is up, +X is where the hands travel at impact (roughly the target)
/// and +Y completes a right-handed frame.
public struct HandPathPoint: Sendable, Hashable, Identifiable {
    public var timestamp: TimeInterval
    public var position: Vector3
    /// `position` projected onto the plane fitted through the downswing.
    public var planePosition: Vector3
    public var phase: SwingPhase
    public var id: TimeInterval { timestamp }

    public init(timestamp: TimeInterval, position: Vector3, planePosition: Vector3, phase: SwingPhase) {
        self.timestamp = timestamp; self.position = position; self.planePosition = planePosition; self.phase = phase
    }
}

/// Estimated hand path from takeaway to finish.
///
/// Assumes a rigid 0.62 m arm swinging about a fixed shoulder, hanging down the swing plane at address and
/// turning with the sensor. Shoulder movement and elbow bend are not observable from one sensor, so this
/// shows shape, not measured position. Empty when the data cannot support it.
public func estimatedHandPath(swing: SwingTimeline, samples: [MotionSample], settings: UserSettings) -> [HandPathPoint] {
    let clean = Signal.cleaned(samples)
    let window = swing.takeaway...max(swing.takeaway, swing.finish)
    guard let quality = Signal.quality(source: .watch, samples: clean, window: window, clockUncertainty: 0),
          let stream = Stream(clean, quality: quality, timeline: swing, calibration: nil, detector: .watch),
          let path = handPath(stream, swing: swing) else { return [] }
    return path.points.map { time, p in
        HandPathPoint(timestamp: time, position: p,
                      planePosition: p - simd_dot(p - path.center, path.normal) * path.normal,
                      phase: swing.phase(at: time) ?? .finish)
    }
}

/// Points in the frame of `HandPathPoint` with the plane of the downswing.
struct HandPath {
    var points: [(time: TimeInterval, position: Vector3)]
    var center: Vector3
    var normal: Vector3

    /// Points from takeaway to top, on to impact, and on to the finish.
    private static let shares = [14, 8, 10]

    /// Points spread evenly along each part of the path, relative to the hands at takeaway.
    func sketch(_ t: SwingTimeline) -> PathSketch? {
        // Straight up the plane, and level along it toward the target.
        let up = simd_normalizeSafe(Vector3(0, 0, 1) - normal.z * normal)
        var along = simd_cross(up, normal)
        if along.x < 0 { along = -along }
        guard let origin = points.first?.position, let top = points.firstIndex(where: { $0.time >= t.top }),
              let impact = points.firstIndex(where: { $0.time >= t.impact }),
              top > 0, impact > top, impact < points.count - 1, simd_length(up) > 0.5 else { return nil }
        var picked = [0]
        for (range, count) in zip([(0, top), (top, impact), (impact, points.count - 1)], Self.shares) {
            var length = [0.0]
            for i in range.0..<range.1 { length.append(length.last! + simd_distance(points[i].position, points[i + 1].position)) }
            var j = 0
            // The first point of all is already there.
            let steps = picked.count == 1 ? count - 1 : count
            for k in 1...steps {
                while j < length.count - 1, length[j] < length.last! * Double(k) / Double(steps) { j += 1 }
                picked.append(k == steps ? range.1 : range.0 + j)
            }
        }
        let flat = picked.map { points[$0].position - origin }
        return PathSketch(x: flat.map { Float(simd_dot($0, along)) }, y: flat.map { Float(simd_dot($0, up)) },
                          top: Self.shares[0] - 1, impact: Self.shares[0] + Self.shares[1] - 1)
    }
}

/// nil when gaps, a missing address or an unclear swing axis would make the drawing misleading.
func handPath(_ stream: Stream, swing: SwingTimeline) -> HandPath? {
    guard swing.isOrdered, stream.quality.completeness >= 0.5, stream.quality.largestGap < 0.25,
          let base = stream.baseline else { return nil }
    let axis = simd_normalizeSafe(stream.rotation(stream.indices(swing.top, swing.impact)))
    let down = Vector3(0, 0, -1)
    let hanging = down - simd_dot(down, axis) * axis
    guard simd_length(axis) > 0.5, simd_length(hanging) > 0.1 else { return nil }
    let arm = simd_normalize(hanging) * SwingAnalyzer.Configuration().armRadius

    // Turn the picture so the hands move along +X at impact.
    let travel = simd_cross(axis, arm)
    let heading = Quaternion(angle: -atan2(travel.y, travel.x), axis: Vector3(0, 0, 1))
    let fromAddress = base.attitude.inverse
    let step = 2 // 100 Hz is plenty for drawing
    let range = stream.indices(swing.takeaway, swing.finish)
    let points = Swift.stride(from: range.lowerBound, to: range.upperBound, by: step).map { i in
        (time: stream.start + Double(i) * Stream.interval, position: heading.act((stream.attitude[i] * fromAddress).act(arm)))
    }
    let axisNormal = heading.act(axis)
    let downswing = points.filter { $0.time >= swing.top && $0.time <= swing.followThrough }.map(\.position)
    // The arc of a putt is so short that a fitted plane can point anywhere. Then the swing axis is the better normal.
    if let plane = fittedPlane(downswing), abs(simd_dot(plane.normal, axisNormal)) > 0.85 {
        return HandPath(points: points, center: plane.center, normal: plane.normal)
    }
    return HandPath(points: points, center: heading.act(arm), normal: axisNormal)
}

/// Least-squares plane. nil when points are too few or nearly on a line.
public func fittedPlane(_ points: [Vector3]) -> (center: Vector3, normal: Vector3)? {
    guard !points.isEmpty else { return nil }
    let center = points.reduce(.zero, +) / Double(points.count)
    return planeNormal(points.map { $0 - center }).map { (center, $0) }
}

/// Upward unit normal of the best plane through the origin containing `vectors`.
func planeNormal(_ vectors: [Vector3]) -> Vector3? {
    guard vectors.count >= 4 else { return nil }
    let m = vectors.reduce(simd_double3x3()) { $0 + simd_double3x3(columns: ($1 * $1.x, $1 * $1.y, $1 * $1.z)) }
    let trace = m[0, 0] + m[1, 1] + m[2, 2]
    // The normal is the smallest eigenvector. The largest column cross product starts close to it ...
    let candidates = [simd_cross(m.columns.1, m.columns.2), simd_cross(m.columns.2, m.columns.0), simd_cross(m.columns.0, m.columns.1)]
    guard trace > 1e-12, var normal = candidates.max(by: { simd_length($0) < simd_length($1) }),
          simd_length(normal) > 1e-4 * trace * trace else { return nil }
    normal = simd_normalize(normal)
    // ... and inverse iteration finishes the job.
    let inverse = (m + simd_double3x3(diagonal: Vector3(repeating: trace * 1e-6))).inverse
    for _ in 0..<5 { normal = simd_normalize(inverse * normal) }
    return normal.z < 0 ? -normal : normal
}
