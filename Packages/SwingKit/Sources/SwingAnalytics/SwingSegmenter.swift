import Foundation
import simd
import SwingCore

/// Compact detector sample: rotation and acceleration in the reference frame, so mounting does not matter.
struct FrameSample: Sendable {
    var time: TimeInterval
    var rate: Vector3
    var acceleration: Vector3
}

/// Finds swing boundaries by looking back over buffered samples once a fast lobe has ended.
///
/// All rates pass through a zero-lag filter, so boundaries do not inherit the live filter's delay.
///
/// **Top** is the reversal of rotation about the dominant axis (the axis along which back and down
/// rotation oppose), interpolated to the zero crossing. Speed also dips elsewhere, so magnitude is not used.
///
/// **Impact, wrist and arm sensors.** The mean of two events: peak rotation rate, and the moment
/// the arm returns to its address angle. If they disagree by more than 40% of the downswing the
/// rate peak wins. A shock in the acceleration near them (ball or turf contact) takes precedence.
///
/// **Phone.** Hips reverse before the arms reach the top and peak before the ball is struck. Both leads are
/// assumed to be fixed fractions of the hips' own reversal-to-peak time (`hipTopFraction`,
/// `hipImpactFraction`). These are rough assumptions, not measured on golfers, and sequencing varies
/// between people, so phone-only tempo is much coarser than tempo from the wrist.
struct SwingSegmenter {
    static let hipTopFraction = 0.2
    static let hipImpactFraction = 0.38
    private static let interval = 0.01

    let configuration: DetectorConfiguration

    /// - Parameters:
    ///   - lobe: time span of the fast lobe that may be a downswing and follow-through.
    ///   - earliest: end of the previous swing; nothing before it is considered.
    func segment(_ samples: [FrameSample], lobe: ClosedRange<TimeInterval>, earliest: TimeInterval)
        -> (timeline: SwingTimeline, confidence: Double)? {
        let c = configuration
        guard let grid = Grid(samples, from: earliest, interval: Self.interval, cutoff: c.cutoff) else { return nil }
        let rate = grid.rate
        let lobeStart = max(1, grid.index(lobe.lowerBound)), lobeEnd = min(rate.count - 2, grid.index(lobe.upperBound))
        guard lobeStart < lobeEnd else { return nil }

        let vertical = Vector3(0, 0, 1)
        func strength(_ v: Vector3) -> Double { c.usesHipRotation ? abs(v.z) : simd_length(v) }
        guard var peak = (lobeStart...lobeEnd).max(by: { strength(rate[$0]) < strength(rate[$1]) }),
              strength(rate[peak]) >= c.minimumPeakRate else { return nil }
        var axis = c.usesHipRotation ? (rate[peak].z >= 0 ? vertical : -vertical) : simd_normalize(rate[peak])

        // Two rounds: the first axis comes from the peak alone, the second from both halves of the swing.
        var s: [Double] = [], top = 0, onset = 0, backPeak = 0.0, opposition = 0.0
        for round in 0..<2 {
            s = rate.map { simd_dot($0, axis) }
            guard let p = (lobeStart...lobeEnd).max(by: { s[$0] < s[$1] }), s[p] > 0 else { return nil }
            peak = p
            guard let t = (1...peak).last(where: { s[$0 - 1] <= 0 && s[$0] > 0 }) else { return nil }
            top = t
            guard let back = backswing(s, top: top, downPeak: s[peak]) else { return nil }
            onset = back.onset
            backPeak = back.peak
            let backRotation = rate[onset..<top].reduce(.zero, +), downRotation = rate[top...peak].reduce(.zero, +)
            let lengths = simd_length(backRotation) * simd_length(downRotation)
            guard lengths > 1e-9 else { return nil }
            opposition = -simd_dot(backRotation, downRotation) / lengths
            if c.usesHipRotation || round == 1 { break }
            let combined = simd_normalize(downRotation) - simd_normalize(backRotation)
            guard simd_length(combined) > 0.5 else { return nil }
            axis = simd_normalize(combined)
        }
        guard c.usesHipRotation || opposition >= c.minimumAxisOpposition else { return nil }
        let downPeak = s[peak]
        guard downPeak >= c.minimumPeakRate * 0.7, downPeak >= backPeak * c.minimumPeakRatio else { return nil }

        // Boundaries.
        let reversal = grid.crossing(s, before: top, level: 0)
        var topTime = reversal
        let takeaway = max(grid.start, takeawayTime(s, onset: onset, peak: backPeak, grid: grid))
        var end = peak
        while end + 1 < s.count, s[end + 1] > 0.08 * downPeak,
              Double(end - peak) * Self.interval < c.maximumFollowThrough { end += 1 }

        var angle = [Double](repeating: 0, count: s.count)
        for i in onset + 1..<s.count { angle[i] = angle[i - 1] + (s[i] + s[i - 1]) * Self.interval / 2 }
        let backRotation = -angle[top]
        guard backRotation >= c.minimumBackswingRotation,
              angle[end] + backRotation >= backRotation * c.minimumForwardRotationRatio else { return nil }

        // The arm is fastest near its address angle. Reaching and gesturing peak elsewhere.
        guard c.peakAngleFraction.contains(angle[peak] / backRotation) else { return nil }

        // Forearm roll tilts the dominant axis, which would pull the peak early, so time the total rate.
        let near = max(top + 1, peak - 6)...min(rate.count - 2, peak + 6)
        let fastest = near.max { strength(rate[$0]) < strength(rate[$1]) } ?? peak
        let peakTime = grid.time(fastest) + Self.interval * Signal.parabolicOffset(
            strength(rate[fastest - 1]), strength(rate[fastest]), strength(rate[fastest + 1]))
        let impact: TimeInterval
        if c.usesHipRotation {
            topTime = reversal + Self.hipTopFraction * (peakTime - reversal)
            impact = peakTime + Self.hipImpactFraction * (peakTime - reversal)
        } else {
            let returnTime = (top...end).first { angle[$0] >= 0 }.map { grid.crossing(angle, before: $0, level: 0) }
            impact = wristImpact(samples, peakTime: peakTime, returnTime: returnTime, top: topTime)
        }

        let back = topTime - takeaway, down = impact - topTime
        guard c.backswingDuration.contains(back), c.downswingDuration.contains(down),
              c.tempoRatio.contains(back / down) else { return nil }

        // Share of all rotation that happened about one axis.
        func share(_ moving: ArraySlice<Vector3>) -> Double {
            let total = moving.reduce(0) { $0 + simd_length($1) }, net = moving.reduce(.zero, +)
            return total > 0 ? (c.usesHipRotation ? abs(net.z) : simd_length(net)) / total : 0
        }
        let planarity = c.usesHipRotation ? min(share(rate[top...peak]), share(rate[onset..<top])) : share(rate[top...peak])
        guard planarity >= c.minimumPlanarity else { return nil }

        // Address: how quiet was the moment before takeaway?
        let before = samples.filter { $0.time >= takeaway - 0.35 && $0.time < takeaway - 0.03 && $0.time >= earliest }
        let hasAddress = before.count >= 3
        let addressRate = hasAddress ? before.reduce(0) { $0 + simd_length($1.rate) } / Double(before.count) : backPeak
        if let limit = c.maximumAddressRateFraction {
            guard hasAddress, addressRate <= max(limit * backPeak, c.stillRate) else { return nil }
            let power = before.reduce(0) { $0 + simd_length_squared($1.acceleration) } / Double(before.count)
            guard power.squareRoot() <= c.maximumAddressAcceleration else { return nil }
        }
        var addressIndex = grid.index(takeaway)
        let earliestAddress = max(0, addressIndex - 150)
        while addressIndex > earliestAddress, simd_length(rate[addressIndex - 1]) < c.stillRate { addressIndex -= 1 }
        let address = min(grid.time(addressIndex), max(grid.start, takeaway - 0.1))

        // Phases inside the swing.
        let backswingStart = (onset...top).first { -angle[$0] >= 0.2 * backRotation }.map(grid.time) ?? takeaway
        let downswingStart = (top...peak).first { s[$0] >= 0.2 * downPeak }.map(grid.time) ?? topTime
        let followStart = min(max(impact + 0.02, (peak...end).first { s[$0] < 0.8 * downPeak }.map(grid.time) ?? impact),
                              impact + 0.1)
        let finish = max(grid.time(end), followStart + 0.02)
        let backswing = min(max(backswingStart, takeaway), topTime)
        let downswing = min(max(downswingStart, topTime), impact)
        let timeline = SwingTimeline(
            address: address, takeaway: takeaway, backswing: backswing, top: topTime,
            transition: min(topTime + 0.25 * (downswing - topTime), downswing), downswing: downswing,
            impact: impact, followThrough: followStart, finish: finish)
        guard timeline.isOrdered else { return nil }

        var confidence = c.baseConfidence
        // Turning the wrong way for the configured hand is suspicious, but the setting may be wrong.
        if let turn = c.expectedVerticalTurn, turn * axis.z < -0.2 { confidence *= 0.5 }
        confidence *= 0.7 + 0.3 * Signal.ramp(planarity, c.minimumPlanarity, 0.9)
        confidence *= 0.7 + 0.3 * Signal.ramp(downPeak / c.minimumPeakRate, 0.8, 1.5)
        confidence *= 0.7 + 0.3 * (1 - Signal.ramp(addressRate / max(backPeak, 1e-6), 0.1, 0.7))
        confidence *= 1 - 0.6 * Signal.ramp(largestGap(samples, takeaway...finish), 0.03, c.maximumGap)
        return (timeline, min(1, confidence))
    }

    /// Walks back from the top through an optional pause and the reverse lobe to where it began.
    private func backswing(_ s: [Double], top: Int, downPeak: Double) -> (onset: Int, peak: Double)? {
        let limit = max(0, top - Int((configuration.backswingDuration.upperBound + 0.3) / Self.interval))
        let meaningful = 0.12 * downPeak
        var peak = 0.0, i = top - 1
        while i > limit {
            peak = max(peak, -s[i])
            if peak >= meaningful, -s[i] <= max(0.05 * peak, min(configuration.onsetFloor, 0.2 * peak)) { return (i, peak) }
            i -= 1
        }
        return nil
    }

    /// Thresholds fire late because motion starts gradually. Rate is taken to grow as a power of time;
    /// the power comes from the spacing of three crossings at doubling levels, and the curve is
    /// extended back to zero.
    private func takeawayTime(_ s: [Double], onset: Int, peak: Double, grid: Grid) -> TimeInterval {
        let low = max(0.05 * peak, min(configuration.onsetFloor, 0.2 * peak))
        let times = [low, 2 * low, 4 * low].map { level in
            (onset + 1..<s.count).first { -s[$0] >= level }.map { grid.crossing(s, before: $0, level: -level) }
        }
        guard let t1 = times[0], let t2 = times[1], let t3 = times[2], t2 > t1, t3 > t2 else { return times[0] ?? grid.time(onset) }
        // For rate = c·t^p, (t3 - t2) / (t2 - t1) = 2^(1/p). Linear and quadratic onsets bound p.
        let inversePower = min(1, max(0.5, log2((t3 - t2) / (t2 - t1))))
        return t1 - min((t3 - t1) / (pow(4, inversePower) - 1), 0.15)
    }

    private func wristImpact(_ samples: [FrameSample], peakTime: TimeInterval, returnTime: TimeInterval?,
                             top: TimeInterval) -> TimeInterval {
        var estimate = peakTime, range = peakTime - 0.04...peakTime + 0.04
        if let returnTime, abs(returnTime - peakTime) <= 0.4 * (peakTime - top) {
            estimate = (peakTime + returnTime) / 2
            range = min(peakTime, returnTime) - 0.04...max(peakTime, returnTime) + 0.04
        }
        // Shock: a sample-to-sample acceleration jump far above the surrounding downswing.
        let nearby = samples.filter { $0.time >= top && $0.time <= range.upperBound + 0.15 }
        let jumps = zip(nearby, nearby.dropFirst()).map { (($0.time + $1.time) / 2, simd_length($1.acceleration - $0.acceleration)) }
        guard jumps.count >= 10 else { return estimate }
        let median = jumps.map(\.1).sorted()[jumps.count / 2]
        let candidates = jumps.filter { range.contains($0.0) }
        // Vibration outlasts contact, so take the first strong jump rather than the strongest.
        if let strongest = candidates.map(\.1).max(), strongest > max(2, 5 * median),
           let first = candidates.first(where: { $0.1 >= 0.5 * strongest }) {
            return first.0
        }
        return estimate
    }

    private func largestGap(_ samples: [FrameSample], _ range: ClosedRange<TimeInterval>) -> TimeInterval {
        zip(samples, samples.dropFirst()).reduce(0) {
            $1.1.time > range.lowerBound && $1.0.time < range.upperBound ? max($0, $1.1.time - $1.0.time) : $0
        }
    }
}

/// Uniform, zero-lag filtered copy of the look-back window.
private struct Grid {
    let start: TimeInterval
    let interval: TimeInterval
    let rate: [Vector3]

    init?(_ samples: [FrameSample], from earliest: TimeInterval, interval: TimeInterval, cutoff: Double) {
        guard let first = samples.firstIndex(where: { $0.time >= earliest }), let last = samples.last,
              last.time - samples[first].time > 0.3 else { return nil }
        start = samples[first].time
        self.interval = interval
        let count = Int((last.time - start) / interval) + 1
        var values: [Vector3] = []
        values.reserveCapacity(count)
        var j = first
        for i in 0..<count {
            let t = start + Double(i) * interval
            while j + 1 < samples.count - 1, samples[j + 1].time < t { j += 1 }
            let a = samples[j], b = samples[min(j + 1, samples.count - 1)]
            let f = b.time > a.time ? min(1, max(0, (t - a.time) / (b.time - a.time))) : 0
            values.append(a.rate + (b.rate - a.rate) * f)
        }
        rate = Signal.zeroLagLowPass(values, cutoff: cutoff, interval: interval)
    }

    func time(_ i: Int) -> TimeInterval { start + Double(i) * interval }
    func index(_ t: TimeInterval) -> Int { min(rate.count - 1, max(0, Int(((t - start) / interval).rounded()))) }

    /// Interpolated time at which `values` passes `level` between `i - 1` and `i`.
    func crossing(_ values: [Double], before i: Int, level: Double) -> TimeInterval {
        guard i > 0, i < values.count else { return time(max(0, min(i, values.count - 1))) }
        let step = values[i] - values[i - 1]
        let f = abs(step) > 1e-12 ? min(1, max(0, (level - values[i - 1]) / step)) : 1
        return time(i - 1) + f * interval
    }
}
