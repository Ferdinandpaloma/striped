import Foundation
import simd
import SwingCore

/// Small, allocation-light signal helpers shared by the detector and the analyzer.
public enum Signal {
    /// True when every component is usable.
    public static func isValid(_ s: MotionSample) -> Bool {
        let q = s.attitude
        let sum = s.timestamp + q.w + q.x + q.y + q.z + s.rotationRate.sum() + s.userAcceleration.sum() + s.gravity.sum()
        let norm = q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z
        return sum.isFinite && norm > 0.25 && norm < 4
    }

    /// Drops invalid samples, repairs small ordering faults, removes duplicate timestamps, normalizes attitudes.
    public static func cleaned(_ samples: [MotionSample]) -> [MotionSample] {
        var valid = samples.filter(isValid)
        if zip(valid, valid.dropFirst()).contains(where: { $0.timestamp > $1.timestamp }) {
            valid.sort { $0.timestamp < $1.timestamp }
        }
        var output: [MotionSample] = []
        output.reserveCapacity(valid.count)
        for var sample in valid {
            if let last = output.last, sample.timestamp - last.timestamp < 1e-5 { continue }
            sample.attitude = sample.attitude.normalized
            output.append(sample)
        }
        return output
    }

    /// Median spacing in seconds; robust to dropouts. nil below 3 samples.
    public static func medianInterval(_ samples: [MotionSample]) -> TimeInterval? {
        guard samples.count >= 3 else { return nil }
        let steps = zip(samples, samples.dropFirst()).map { $1.timestamp - $0.timestamp }.sorted()
        let median = steps[steps.count / 2]
        return median > 0 ? median : nil
    }

    public struct Gap: Sendable, Hashable {
        public var start, end: TimeInterval
        public var duration: TimeInterval { end - start }
    }

    /// Spans between neighbours longer than `threshold`, or 2.5 nominal intervals when nil.
    public static func gaps(in samples: [MotionSample], threshold: TimeInterval? = nil) -> [Gap] {
        guard let limit = threshold ?? medianInterval(samples).map({ $0 * 2.5 }) else { return [] }
        return zip(samples, samples.dropFirst()).compactMap {
            $1.timestamp - $0.timestamp > limit ? Gap(start: $0.timestamp, end: $1.timestamp) : nil
        }
    }

    /// Quality over `window`; missing data at either end counts as a gap.
    public static func quality(source: SensorSource, samples: [MotionSample], window: ClosedRange<TimeInterval>,
                               clockUncertainty: TimeInterval) -> StreamQuality? {
        let inside = samples.filter { window.contains($0.timestamp) }
        guard let interval = medianInterval(samples), let first = inside.first, let last = inside.last else { return nil }
        let span = window.upperBound - window.lowerBound
        var largest = max(first.timestamp - window.lowerBound, window.upperBound - last.timestamp)
        for (a, b) in zip(inside, inside.dropFirst()) { largest = max(largest, b.timestamp - a.timestamp) }
        let expected = max(1, (span / interval).rounded(.down))
        return StreamQuality(source: source, sampleRate: 1 / interval,
                             completeness: min(1, Double(inside.count) / expected),
                             largestGap: largest, clockUncertainty: clockUncertainty)
    }

    /// Interpolates one sample; attitude by slerp, vectors linearly.
    public static func interpolate(_ a: MotionSample, _ b: MotionSample, at time: TimeInterval) -> MotionSample {
        let span = b.timestamp - a.timestamp
        let f = span > 0 ? min(1, max(0, (time - a.timestamp) / span)) : 0
        return MotionSample(timestamp: time, attitude: a.attitude.slerp(to: b.attitude, fraction: f),
                            rotationRate: simd_mix(a.rotationRate, b.rotationRate, Vector3(repeating: f)),
                            userAcceleration: simd_mix(a.userAcceleration, b.userAcceleration, Vector3(repeating: f)),
                            gravity: simd_mix(a.gravity, b.gravity, Vector3(repeating: f)))
    }

    /// Uniformly resamples cleaned input. Splits nowhere: returns only the leading run if a gap exceeds `maxGap`.
    public static func resample(_ samples: [MotionSample], interval: TimeInterval, maxGap: TimeInterval) -> [MotionSample] {
        guard let first = samples.first, let last = samples.last, interval > 0 else { return [] }
        var output: [MotionSample] = []
        output.reserveCapacity(Int((last.timestamp - first.timestamp) / interval) + 1)
        var j = 0, step = 0
        while true {
            let t = first.timestamp + Double(step) * interval
            guard t <= last.timestamp else { break }
            while j + 1 < samples.count, samples[j + 1].timestamp < t { j += 1 }
            guard j + 1 < samples.count else { output.append(samples[j]); break }
            if samples[j + 1].timestamp - samples[j].timestamp > maxGap, t > samples[j].timestamp { break }
            output.append(interpolate(samples[j], samples[j + 1], at: t))
            step += 1
        }
        return output
    }

    /// Second-order Butterworth low-pass run forwards and backwards: no phase lag. Not causal.
    public static func zeroLagLowPass(_ x: [Vector3], cutoff: Double, interval: TimeInterval) -> [Vector3] {
        guard x.count > 3, interval > 0, cutoff > 0, cutoff < 0.45 / interval else { return x }
        // Two passes square the response; widen each so the combined -3 dB point is `cutoff`.
        let k = tan(.pi * min(0.49, cutoff * 1.247 * interval))
        let norm = 1 / (1 + 2.0.squareRoot() * k + k * k)
        let b0 = k * k * norm, a1 = 2 * (k * k - 1) * norm, a2 = (1 - 2.0.squareRoot() * k + k * k) * norm
        var y = x
        func pass(_ indices: some Sequence<Int>, seed: Vector3) {
            var x1 = seed, x2 = seed, y1 = seed, y2 = seed
            for i in indices {
                let input = y[i]
                let sum = input + 2 * x1 + x2
                let out = b0 * sum - a1 * y1 - a2 * y2
                x2 = x1; x1 = input; y2 = y1; y1 = out
                y[i] = out
            }
        }
        pass(0..<y.count, seed: y[0])
        pass((0..<y.count).reversed(), seed: y[y.count - 1])
        return y
    }

    /// Running trapezoidal integral, starting at zero.
    public static func integrate(_ x: [Vector3], interval: TimeInterval) -> [Vector3] {
        var total = Vector3.zero
        var output = [Vector3](repeating: .zero, count: x.count)
        for i in x.indices.dropFirst() {
            total += (x[i] + x[i - 1]) * (interval / 2)
            output[i] = total
        }
        return output
    }

    /// Sign-aligned average of nearby attitudes.
    public static func meanAttitude(_ attitudes: [Quaternion]) -> Quaternion? {
        guard let first = attitudes.first else { return nil }
        var sum = SIMD4<Double>.zero
        for q in attitudes {
            let sign: Double = q.w * first.w + q.x * first.x + q.y * first.y + q.z * first.z < 0 ? -1 : 1
            sum += sign * SIMD4(q.w, q.x, q.y, q.z)
        }
        return Quaternion(w: sum[0], x: sum[1], y: sum[2], z: sum[3]).normalized
    }

    /// Heading-free body frame: +Z up, +X along the horizontal part of the device's X axis at address
    /// (device Y when X is close to vertical). Returns the device → body rotation at address.
    public static func deviceToBody(addressAttitude q: Quaternion) -> Quaternion {
        let forward = horizontalHeading(of: q)
        return (Quaternion(angle: -atan2(forward.y, forward.x), axis: Vector3(0, 0, 1)) * q).normalized
    }

    static func horizontalHeading(of q: Quaternion) -> Vector3 {
        for axis in [Vector3(1, 0, 0), Vector3(0, 1, 0)] {
            var v = q.act(axis)
            v.z = 0
            if simd_length(v) > 0.35 { return simd_normalize(v) }
        }
        return Vector3(1, 0, 0)
    }

    static func ramp(_ x: Double, _ zero: Double, _ one: Double) -> Double {
        min(1, max(0, (x - zero) / (one - zero)))
    }

    /// Sub-sample offset (in samples, -0.5...0.5) of a peak from its neighbours.
    static func parabolicOffset(_ a: Double, _ b: Double, _ c: Double) -> Double {
        let d = a - 2 * b + c
        return abs(d) > 1e-12 ? min(0.5, max(-0.5, 0.5 * (a - c) / d)) : 0
    }
}
