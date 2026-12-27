import Foundation
import SwingCore
import simd

/// Finds one swing in a filmed take and measures how far the hips moved sideways.
///
/// Lengths are in image heights. Speeds and distances are judged relative to the golfer's nose-to-ankle extent, so
/// they do not depend on how large the golfer is in the picture.
public enum SwayAnalyzer {
    /// Nose to ankle joint as a share of standing height: the nose is at about 0.91 and the ankle joint at 0.04 of
    /// stature in common body proportion tables. It differs by a few percent between people, and sway with it.
    static let noseToAnkle = 0.87

    private static let step = 0.01
    private static let minimumConfidence = PoseConfiguration().minimumConfidence

    /// `frames` must be unsmoothed: live smoothing lags behind fast hips.
    public static func analyze(_ frames: [PoseFrame], heightInches: Double, handedness: Handedness) -> Result<CameraSway, SwayProblem> {
        do throws(SwayProblem) { return .success(try measure(frames, heightInches, handedness)) } catch { return .failure(error) }
    }

    private static func measure(_ input: [PoseFrame], _ height: Double, _ hand: Handedness) throws(SwayProblem) -> CameraSway {
        var frames: [PoseFrame] = []
        for frame in input where frame.timestamp.isFinite && frame.timestamp > frames.last?.timestamp ?? -.infinity { frames.append(frame) }
        guard let first = frames.first?.timestamp, let last = frames.last?.timestamp, frames.count >= 20, height.isFinite, height > 0 else {
            throw .notVisible
        }
        let interval = median(zip(frames.dropFirst(), frames).map { $0.timestamp - $1.timestamp })!
        guard interval <= 1 / 22.0 else { throw .tooFewFrames }

        func at(_ joint: PoseJoint, _ frame: PoseFrame) -> SIMD2<Double>? { frame.position(joint, minimumConfidence: minimumConfidence) }
        func pairs(_ a: PoseJoint, _ b: PoseJoint) -> [(time: Double, a: SIMD2<Double>, b: SIMD2<Double>)] {
            frames.compactMap { f in if let p = at(a, f), let q = at(b, f) { (f.timestamp, p, q) } else { nil } }
        }
        let isRight = hand == .right
        let hips = pairs(isRight ? .leftHip : .rightHip, isRight ? .rightHip : .leftHip)
        let ankles = pairs(.leftAnkle, .rightAnkle), shoulders = pairs(.leftShoulder, .rightShoulder)
        guard [hips.count, ankles.count, shoulders.count].allSatisfy({ $0 * 2 >= frames.count }) else { throw .notVisible }

        // Facing the camera: shoulders and hips are wide compared with the trunk.
        let shoulderHeight = median(shoulders.map { ($0.a.y + $0.b.y) / 2 })!, hipHeight = median(hips.map { ($0.a.y + $0.b.y) / 2 })!
        let trunk = shoulderHeight - hipHeight, across = median(hips.map { $0.a.x - $0.b.x })!
        guard trunk > 0.03 else { throw .notVisible }
        guard median(shoulders.map { abs($0.a.x - $0.b.x) })! >= 0.5 * trunk, abs(across) >= 0.2 * trunk else { throw .notFacing }
        let toTarget = across > 0 ? 1.0 : -1

        let ankleY = Track(ankles.map { ($0.time, ($0.a.y + $0.b.y) / 2) }, floor: 0.02)
        let ankleX = Track(ankles.map { ($0.time, ($0.a.x + $0.b.x) / 2) }, floor: 0.02)
        let nose = Track(frames.compactMap { f in at(.nose, f).map { (f.timestamp, $0.y) } }, floor: 0.02)
        // Each hip on its own first: a jump of one of them is only half as visible in their middle.
        let steady = Track.steady(hips.map { ($0.time, $0.a.x) }, floor: 0.015).intersection(Track.steady(hips.map { ($0.time, $0.b.x) }, floor: 0.015))
        let hipX = Track(hips.indices.filter(steady.contains).map { hips[$0] }.map { ($0.time, toTarget * ($0.a.x + $0.b.x) / 2) }, floor: 0.012, isRobust: true)
        guard let noseY = median(nose.samples.map(\.value)), let footY = median(ankleY.samples.map(\.value)), noseY - footY > 0.1 else {
            throw .notVisible
        }
        let size = noseY - footY

        let hands = handTrack(frames, at)
        let handX = Track(hands.map { ($0.0, toTarget * $0.1.x) }, floor: 0.06), handY = Track(hands.map { ($0.0, $0.1.y) }, floor: 0.06)
        guard let swing = findSwing(handX, handY, from: first, to: last, size: size, interval: interval) else { throw .noSwing }

        let end = swing.impact ?? swing.top
        let during = frames.count { $0.timestamp >= swing.takeaway && $0.timestamp <= end }
        guard Double(during) >= 20 * (end - swing.takeaway) else { throw .tooFewFrames }

        // Scale. Read where the golfer stands still and tall on the spot the swing is made from: walking nearer or
        // further away changes both the extent and where the feet are in the picture.
        let address = swing.address
        guard let addressNose = nose.median(address), let addressFeet = ankleY.median(address), let addressFeetX = ankleX.median(address) else {
            throw .notVisible
        }
        var tall = 0.0
        for start in stride(from: first, to: address.upperBound - 0.5, by: 0.1) {
            let window = start...(start + 0.5)
            let n = nose.values(window), feet = ankleY.values(window)
            guard Double(n.count) * interval >= 0.25, Double(feet.count) * interval >= 0.25,
                  let top = median(n), let bottom = median(feet), let x = ankleX.median(window),
                  spread(n) < 0.035 * size, abs(bottom - addressFeet) < 0.02 * size, abs(x - addressFeetX) < 0.15 * size else { continue }
            tall = max(tall, top - bottom)
        }
        guard tall > 1.05 * (addressNose - addressFeet) else { throw .noTallStance }
        let inches = noseToAnkle * height / tall

        // Hips.
        let width = max(0.04, 1.3 * interval)
        guard let reference = hipX.median(address) else { throw .notVisible }
        func sway(_ time: Double, gap: Double = 4.2) -> Double? {
            hipX.value(time, width: width, maximumGap: max(0.1, gap * interval)).map { ($0 - reference) * inches }
        }
        guard let top = sway(swing.top) else { throw .notVisible }
        var impact = swing.impact.flatMap { sway($0, gap: 3.2) }
        if let value = impact, abs(value) > 12 { impact = nil }
        guard abs(top) <= 10 else { throw .notVisible }
        let downswing = impact == nil ? nil : swing.impact.map { $0 - swing.top }
        let length = swing.top - swing.takeaway + (downswing ?? 0)
        let points = (0..<CameraSway.pointCount).map { sway(swing.takeaway + length * Double($0) / Double(CameraSway.pointCount - 1)) }
        return CameraSway(top: top, impact: impact, backswing: swing.top - swing.takeaway, downswing: downswing, curve: filled(points))
    }

    // MARK: Swing

    private struct Swing {
        /// Standing still over the ball.
        var address: ClosedRange<Double>
        var takeaway, top: Double
        var impact: Double?
    }

    /// The middle of the wrists. While one is hidden, the other stands in with the offset it last had.
    private static func handTrack(_ frames: [PoseFrame], _ at: (PoseJoint, PoseFrame) -> SIMD2<Double>?) -> [(Double, SIMD2<Double>)] {
        var half = SIMD2<Double>(), seen = -Double.infinity
        return frames.compactMap { frame in
            let left = at(.leftWrist, frame), right = at(.rightWrist, frame)
            if let left, let right {
                half = (left - right) / 2; seen = frame.timestamp
                return (frame.timestamp, (left + right) / 2)
            }
            let offset = frame.timestamp - seen < 0.3 ? half : .zero
            return left.map { (frame.timestamp, $0 - offset) } ?? right.map { (frame.timestamp, $0 + offset) }
        }
    }

    /// The last movement that starts from stillness, goes up on the trail side and comes back down fast.
    private static func findSwing(_ x: Track, _ y: Track, from first: Double, to last: Double, size: Double, interval: Double) -> Swing? {
        let width = max(0.025, 1.1 * interval), gap = max(0.12, 3.5 * interval), count = Int((last - first) / step) + 1
        func path(_ width: Double) -> [SIMD2<Double>?] {
            (0..<count).map { i in
                let t = first + Double(i) * step
                guard let a = x.value(t, width: width, maximumGap: gap), let b = y.value(t, width: width, maximumGap: gap) else { return nil }
                return SIMD2(a, b)
            }
        }
        func speeds(_ points: [SIMD2<Double>?]) -> [Double?] {
            points.indices.map { i in
                guard i >= 3, i + 3 < count, let a = points[i - 3], let b = points[i + 3] else { return nil }
                return simd_distance(a, b) / (6 * step * size)
            }
        }
        let points = path(width), speed = speeds(points)
        // Smoother, so that jitter of the pose model does not look like movement.
        let calm = speeds(path(2 * width))
        func time(_ i: Int) -> Double { first + Double(i) * step }

        var found: Swing?
        var i = 0
        while i < count {
            guard let s = calm[i], s < 0.2 else { i += 1; continue }
            var end = i
            while end + 1 < count, let s = calm[end + 1], s < 0.2 { end += 1 }
            defer { i = end + 1 }
            // Long enough to be a stance rather than the turn of a waggle.
            guard end - i >= 18 else { continue }
            let hold = max(i, end - 50)...end
            let rest = SIMD2(median(hold.compactMap { points[$0]?.x })!, median(hold.compactMap { points[$0]?.y })!)
            func rise(_ k: Int) -> Double? { points[k].map { ($0.y - rest.y) / size } }
            func along(_ k: Int) -> Double? { points[k].map { ($0.x - rest.x) / size } }

            // Highest hands before they come down again. Up to 4.5 s, because a waggle may follow the last pause.
            var peak = end, highest = 0.0, isDown = false
            for k in end..<min(count, end + 450) {
                guard let r = rise(k) else { continue }
                if r > highest { highest = r; peak = k } else if highest > 0.2, r < 0.5 * highest { isDown = k - peak < 100; break }
            }
            guard isDown, highest > 0.2, (end...peak).contains(where: { along($0) ?? 0 < -0.1 }) else { continue }

            // The top is where the hands stop near their highest point; after a pause there, where they start down.
            let near = (max(end, peak - 40)...min(count - 1, peak + 25)).filter { rise($0) ?? 0 > 0.8 * highest && speed[$0] != nil }
            guard let slowest = near.compactMap({ speed[$0] }).min(), let top = near.last(where: { speed[$0]! < slowest + 0.15 }) else { continue }
            func leaves(_ distance: Double) -> Int? {
                (end - 10...top).last { k in points[k].map { simd_distance($0, rest) < distance * size } ?? false }
            }
            guard let left = leaves(0.02), let further = leaves(0.06) else { continue }
            // A smooth start is under way before it can be told from noise, so it is traced back.
            let start = max(end - 10, left - min(15, Int(Double(further - left) / 0.6)))
            let back = time(top) - time(start)
            guard (0.3...2.2).contains(back) else { continue }

            // Impact is where the hands are over their address position again, moving toward the target.
            var impact: Double?, comesBack = false
            for k in top..<min(count - 1, top + 80) {
                if let a = along(k), a > 0.05, let r = rise(k), r < 0.8 * highest { comesBack = true }
                guard impact == nil, let a = along(k), let b = along(k + 1), a < 0, b >= 0, let r = rise(k), r < 0.25 else { continue }
                let moment = time(k) + step * a / (a - b)
                if x.isDense(moment, within: max(0.05, 2.1 * interval)), y.isDense(moment, within: max(0.05, 2.1 * interval)) { impact = moment }
                comesBack = true
            }
            guard comesBack else { continue }
            if let moment = impact {
                let down = moment - time(top)
                guard (0.1...0.65).contains(down), down < back * 1.1 else { continue }
            }
            // The stance: up to 0.8 s before the takeaway with the hands near where they rest. Small movements count, so
            // that there are enough frames for a steady reference.
            let settled = max(i + 15, min(start, end))
            var from = settled
            while from > max(0, settled - 80), points[from - 1].map({ simd_distance($0, rest) < 0.06 * size }) ?? true { from -= 1 }
            let address = time(min(from, settled - 15))...time(settled)
            found = Swing(address: address, takeaway: time(start), top: time(top), impact: impact)
        }
        return found
    }

    // MARK: Numbers

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// Distance between the 10th and 90th percentiles.
    private static func spread(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[(sorted.count - 1) * 9 / 10] - sorted[(sorted.count - 1) / 10]
    }

    /// Short holes are bridged in a straight line.
    private static func filled(_ values: [Double?]) -> [Double] {
        let known = values.indices.filter { values[$0] != nil }
        return values.indices.map { i in
            if let v = values[i] { return v }
            guard let after = known.first(where: { $0 > i }) else { return known.last.flatMap { values[$0] } ?? 0 }
            guard let before = known.last(where: { $0 < i }) else { return values[after]! }
            return values[before]! + (values[after]! - values[before]!) * Double(i - before) / Double(after - before)
        }
    }

    /// One coordinate over time, without single-frame jumps. Smoothing looks equally far back and ahead, so it does
    /// not delay fast movement.
    private struct Track {
        let samples: [(time: Double, value: Double)]

        /// Lets jumps too small to be removed lose their weight. Slower, so only for what is reported.
        let isRobust: Bool

        init(_ raw: [(Double, Double)], floor: Double, isRobust: Bool = false) {
            let kept = Self.steady(raw, floor: floor)
            samples = raw.indices.filter(kept.contains).map { (raw[$0].0, raw[$0].1) }
            self.isRobust = isRobust
        }

        /// Samples close to the median of their neighbours.
        static func steady(_ raw: [(Double, Double)], floor: Double) -> Set<Int> {
            Set(raw.indices.filter { i in
                let near = (max(0, i - 3)...min(raw.count - 1, i + 3)).filter { abs(raw[$0].0 - raw[i].0) < 0.15 }.map { raw[$0].1 }
                let middle = SwayAnalyzer.median(near)!, deviation = SwayAnalyzer.median(near.map { abs($0 - middle) })!
                return abs(raw[i].1 - middle) <= max(floor, 6 * deviation)
            })
        }

        /// Index of the first sample at or after `time`.
        private func next(_ time: Double) -> Int {
            var low = 0, high = samples.count
            while low < high {
                let middle = (low + high) / 2
                if samples[middle].time < time { low = middle + 1 } else { high = middle }
            }
            return low
        }

        func values(_ range: ClosedRange<Double>) -> [Double] {
            var result: [Double] = [], i = next(range.lowerBound)
            while i < samples.count, samples[i].time <= range.upperBound { result.append(samples[i].value); i += 1 }
            return result
        }

        func median(_ range: ClosedRange<Double>) -> Double? {
            let found = values(range)
            return found.count >= 4 ? SwayAnalyzer.median(found) : nil
        }

        func isDense(_ time: Double, within gap: Double) -> Bool {
            let i = next(time)
            return i > 0 && i < samples.count && samples[i].time - samples[i - 1].time <= gap
        }

        /// Quadratic fitted around `time` with Gaussian weights. nil inside a gap in the samples and at the ends.
        func value(_ time: Double, width: Double, maximumGap: Double) -> Double? {
            guard isDense(time, within: maximumGap) else { return nil }
            var i = next(time - 3 * width), near: [(d: Double, value: Double, weight: Double)] = []
            while i < samples.count, samples[i].time <= time + 3 * width {
                let d = (samples[i].time - time) / width
                near.append((d, samples[i].value, exp(-d * d / 2)))
                i += 1
            }
            var trust = near.map { _ in 1.0 }, result: Double?
            for _ in 0..<(isRobust ? 4 : 1) {
                var m = simd_double3x3(), v = SIMD3<Double>()
                for (p, t) in zip(near, trust) {
                    let w = p.weight * t, basis = SIMD3(1, p.d, p.d * p.d)
                    m += simd_double3x3(basis * w, basis * p.d * w, basis * p.d * p.d * w)
                    v += basis * w * p.value
                }
                guard near.count >= 5, abs(m.determinant) > 1e-6 else { break }
                let fit = m.inverse * v
                result = fit.x
                guard isRobust else { break }
                let misses = near.map { abs($0.value - fit.x - fit.y * $0.d - fit.z * $0.d * $0.d) }
                let scale = max(0.002, 1.5 * SwayAnalyzer.median(misses)!)
                trust = misses.map { 1 / (1 + pow($0 / (2 * scale), 4)) }
            }
            if let result { return result }
            let k = next(time), a = samples[k - 1], b = samples[k]
            return a.value + (b.value - a.value) * (time - a.time) / (b.time - a.time)
        }
    }
}
