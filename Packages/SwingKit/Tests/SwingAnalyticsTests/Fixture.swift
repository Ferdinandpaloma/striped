import Foundation
import simd
import SwingCore
@testable import SwingAnalytics

/// Test-only motion generator, deliberately independent of SwingSimulation.
/// Orientation is defined in closed form; rates and accelerations come from differentiating it.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state &* 0x2545F4914F6CDD1D
    }
    mutating func gaussian() -> Double {
        (-2 * log(Double.random(in: 1e-12...1, using: &self))).squareRoot() * cos(2 * .pi * Double.random(in: 0...1, using: &self))
    }
    mutating func vector() -> Vector3 { Vector3(gaussian(), gaussian(), gaussian()) }
    mutating func rotation() -> Quaternion {
        Quaternion(w: gaussian(), x: gaussian(), y: gaussian(), z: gaussian()).normalized
    }
}

func deg(_ x: Double) -> Double { x * .pi / 180 }

struct SwingShapeFixture {
    enum Onset { case minimumJerk, sine }
    var hand = Handedness.right
    var address = 1.5
    var back = 0.8
    var pause = 0.0
    var down = 0.27
    var after = 1.2
    var backAngle = deg(150)
    var followAngle = deg(150)
    /// Tilt of the swing plane from horizontal.
    var plane = deg(50)
    /// Forearm roll in the backswing; released through impact.
    var roll = deg(40)
    /// Forearm roll left over at impact, positive = closed for either hand.
    var impactRoll = 0.0
    var onset = Onset.minimumJerk
    var waggle = false

    /// Keeps arm speed continuous through impact.
    var follow: Double { down * followAngle / backAngle }
    var takeaway: Double { address }
    var top: Double { address + back + pause }
    var impact: Double { top + down }
    var finish: Double { impact + follow }
    var duration: Double { finish + after }
    var tempo: Double { (back + pause) / down }
    /// Unit axis about which the downswing is a positive rotation.
    var axis: Vector3 { Vector3(0, -sin(plane), cos(plane) * hand.mirror) }

    /// Angle about `axis`: 0 at address and impact, -backAngle at the top, +followAngle at the finish.
    func angle(_ t: Double, back a: Double, through b: Double) -> Double {
        switch t {
        case ..<takeaway:
            return waggle ? a * 0.06 * sin(2 * .pi * 1.6 * t) * smooth((address - 0.25 - t) / 0.1) : 0
        case ..<(takeaway + back): return -a * ease((t - takeaway) / back)
        case ..<top: return -a
        case ..<impact:
            // v ∝ sin²: reaches its peak exactly at impact.
            let x = (t - top) / down
            return -a + a * (x - sin(.pi * x) / .pi)
        case ..<finish:
            let x = (t - impact) / follow
            return b * min(1, x + sin(.pi * x) / .pi)
        default: return b
        }
    }

    func ease(_ x: Double) -> Double {
        switch onset {
        case .minimumJerk: x * x * x * (10 - 15 * x + 6 * x * x)
        case .sine: (1 - cos(.pi * x)) / 2
        }
    }
    func smooth(_ x: Double) -> Double { let c = min(1, max(0, x)); return c * c * (3 - 2 * c) }

    /// Forearm orientation and hand position about the shoulder.
    func wrist(_ t: Double) -> (Quaternion, Vector3) {
        let swing = Quaternion(angle: angle(t, back: backAngle, through: followAngle), axis: axis)
        // Arm hangs down the plane at address.
        let arm = simd_normalize(Vector3(0, 0, -1) + axis.z * axis)
        let twist = Quaternion(angle: hand.mirror * -(angle(t, back: roll, through: roll * followAngle / backAngle)
                                                     + impactRoll * smooth((t - top) / down)), axis: arm)
        return (swing * twist, swing.act(arm * 0.62))
    }

    /// Pelvis: leads the arms by `lead`, turns about vertical with a small tilt.
    func hip(_ t: Double, lead: Double = 0.06, back: Double = deg(42), through: Double = deg(80)) -> (Quaternion, Vector3) {
        let shift = lead * smooth((t - takeaway) / self.back)
        let turn = angle(min(t + shift, duration), back: back, through: through) * hand.mirror
        let tilt = Quaternion(angle: 0.15 * turn, axis: Vector3(1, 0, 0))
        return (Quaternion(angle: turn, axis: Vector3(0, 0, 1)) * tilt, Vector3(0.02 * sin(turn), 0, 0))
    }

    func head(_ t: Double, yaw: Double = deg(12), pitch: Double = deg(5)) -> (Quaternion, Vector3) {
        let a = angle(t, back: 1, through: 1)
        return (Quaternion(angle: yaw * a * hand.mirror, axis: Vector3(0, 0, 1)) * Quaternion(angle: pitch * a, axis: Vector3(1, 0, 0)), .zero)
    }

    static func full(_ hand: Handedness = .right) -> Self { .init(hand: hand) }
    static let pitch = Self(back: 0.65, down: 0.26, backAngle: deg(85), followAngle: deg(80), plane: deg(55), roll: deg(20))
    static let chip = Self(back: 0.55, down: 0.27, backAngle: deg(40), followAngle: deg(35), plane: deg(60), roll: deg(5))
    static let putt = Self(address: 2, back: 0.62, down: 0.31, backAngle: deg(12), followAngle: deg(15), plane: deg(72), roll: 0)
}

struct SensorFixture {
    var rate = 100.0
    var mount = Quaternion.identity
    var gyroNoise = 0.0
    var accelerationNoise = 0.0
    var bias = Vector3.zero
    var jitter = 0.0
    var seed: UInt64 = 1
    var start = 0.0
    /// g; adds a one-sample ball strike at `strikeTime`.
    var strike: (time: Double, size: Double)?

    /// `body(t)` gives body → reference orientation and position in metres.
    func sample(_ duration: Double, _ body: (Double) -> (Quaternion, Vector3)) -> [MotionSample] {
        var random = SeededRandom(seed)
        let h = 0.002
        return (0..<Int(duration * rate)).map { i in
            let t = Double(i) / rate + (jitter > 0 ? Double.random(in: -jitter...jitter, using: &random) / rate : 0)
            let (q, p) = body(t), (qa, pa) = body(t - h), (qb, pb) = body(t + h)
            let attitude = (q * mount).normalized
            let turn = (qb * qa.inverse).rotationVector / (2 * h)
            var acceleration = (pa + pb - 2 * p) / (h * h) / 9.80665
            if let strike, abs(t - strike.time) < 0.5 / rate { acceleration += Vector3(strike.size, 0, strike.size / 2) }
            let toDevice = attitude.inverse
            return MotionSample(timestamp: start + t, attitude: attitude,
                                rotationRate: toDevice.act(turn) + bias + gyroNoise * random.vector(),
                                userAcceleration: toDevice.act(acceleration) + accelerationNoise * random.vector(),
                                gravity: toDevice.act(Vector3(0, 0, -1)))
        }
    }
}

enum Nuisance {
    /// Arm swing with heel strikes; `wander` slowly turns the walker.
    static func walking(minutes: Double, amplitude: Double, cadence: Double, rate: Double = 100, seed: UInt64, hip: Bool = false) -> [MotionSample] {
        var random = SeededRandom(seed)
        let phases = (0..<4).map { _ in Double.random(in: 0...6, using: &random) }
        let sensor = SensorFixture(rate: rate, mount: random.rotation(), gyroNoise: 0.02, accelerationNoise: 0.02, seed: seed)
        return sensor.sample(minutes * 60) { t in
            // Stops for three seconds every twenty, like walking between shots.
            let c = t.truncatingRemainder(dividingBy: 20)
            let gate = min(1, max(0, min(c / 0.8, (17 - c) / 0.8)))
            let w = 2 * .pi * cadence * t
            let a = gate * amplitude * (1 + 0.25 * sin(0.7 * t + phases[0]))
            let heading = 0.5 * sin(0.21 * t + phases[1]) + 0.3 * sin(0.5 * t + phases[2])
            let q = Quaternion(angle: heading + gate * deg(hip ? 7 : 3) * sin(w + 0.4), axis: Vector3(0, 0, 1))
                * Quaternion(angle: a * (sin(w) + 0.2 * sin(2 * w + phases[3])), axis: Vector3(0, 1, 0))
            let bounce = gate * 0.02 * sin(2 * w)
            return (q, q.act(Vector3(0, 0, -0.6)) + Vector3(0, 0, bounce))
        }
    }

    /// Random reaches: out, hold, often back the same way, with rests. Covers picking up balls,
    /// adjusting gloves and gesturing.
    static func handling(minutes: Double, maximumAngle: Double, rate: Double = 100, seed: UInt64) -> [MotionSample] {
        var random = SeededRandom(seed)
        struct Move { var start, duration: Double; var from: Quaternion; var axis: Vector3; var angle: Double }
        var moves: [Move] = [], t = 0.5, q = Quaternion.identity
        while t < minutes * 60 {
            let axis = simd_normalize(random.vector()), angle = Double.random(in: 0.05...1, using: &random) * maximumAngle
            // Peak rate of a minimum-jerk move is 1.875 × angle / duration.
            let duration = max(0.25, angle / Double.random(in: 0.8...3.2, using: &random))
            moves.append(Move(start: t, duration: duration, from: q, axis: axis, angle: angle))
            t += duration + (Bool.random(using: &random) ? 0.05 : Double.random(in: 0.2...2, using: &random))
            if Double.random(in: 0...1, using: &random) < 0.7 {
                let turned = Quaternion(angle: angle, axis: axis) * q
                let back = duration * Double.random(in: 0.7...1.4, using: &random)
                moves.append(Move(start: t, duration: back, from: turned, axis: -axis, angle: angle))
                t += back + Double.random(in: 0.1...2.5, using: &random)
            } else {
                q = (Quaternion(angle: angle, axis: axis) * q).normalized
            }
        }
        let ends = moves
        var i = 0
        let sensor = SensorFixture(rate: rate, mount: random.rotation(), gyroNoise: 0.02, accelerationNoise: 0.02, seed: seed)
        return sensor.sample(minutes * 60) { t in
            while i + 1 < ends.count, ends[i + 1].start <= t { i += 1 }
            while i > 0, ends[i].start > t { i -= 1 }
            let m = ends[i], x = min(1, max(0, (t - m.start) / m.duration))
            let q = Quaternion(angle: m.angle * x * x * x * (10 - 15 * x + 6 * x * x), axis: m.axis) * m.from
            return (q, q.act(Vector3(0, 0, -0.35)))
        }
    }
}

func detect(_ samples: [MotionSample], source: SensorSource = .watch, stroke: StrokeType = .full,
            sensitivity: Double = 0.5) -> [DetectedSwing] {
    var detector = SwingDetector(source: source, stroke: stroke, sensitivity: sensitivity)
    return samples.compactMap { detector.process($0) }
}

func settings(_ hand: Handedness = .right) -> UserSettings {
    var s = UserSettings()
    s.handedness = hand
    s.watchWrist = hand.leadWrist
    s.phonePlacement = .waistband
    return s
}
