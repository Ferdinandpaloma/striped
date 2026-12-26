import Foundation
import simd
import SwingCore

/// Joint angles (rad) and translations (m) of a simplified golfer, relative to the address position.
/// All zero means "still at address", so any two activities that start and end there join smoothly.
///
/// World frame: Z up, X from the golfer to the ball, Y toward a right-handed golfer's target.
/// Values describe a right-handed golfer; `mirrored(_:)` converts them.
struct BodyState {
    /// Arm rotation about the swing-plane normal. Negative in a right-handed backswing.
    var armSwing = 0.0
    /// Rotation about the forearm.
    var forearmRoll = 0.0
    /// Arm rotation about the lateral axis (raising or walking swing).
    var armPitch = 0.0
    var wristHinge = 0.0
    /// Whole-body turn about vertical, shared by every sensor.
    var bodyYaw = 0.0
    var hipYaw = 0.0, hipPitch = 0.0, hipRoll = 0.0
    var headYaw = 0.0, headPitch = 0.0, headRoll = 0.0
    var handShift = Vector3(), hipShift = Vector3(), headShift = Vector3()
    /// Inclination of the hand plane from horizontal, rad. Has no effect while `armSwing` is zero.
    var planeAngle = 55.0.radians

    func scaled(by k: Double) -> BodyState {
        var s = self
        for path in Self.angles { s[keyPath: path] *= k }
        for path in Self.shifts { s[keyPath: path] *= k }
        return s
    }

    func mirrored(_ hand: Handedness) -> BodyState {
        guard hand == .left else { return self }
        var s = self
        for path in Self.mirroredAngles { s[keyPath: path] *= -1 }
        for path in Self.shifts { s[keyPath: path].y *= -1 }
        return s
    }

    // Computed so that the non-Sendable key paths are not global state.
    static var angles: [WritableKeyPath<BodyState, Double>] { mirroredAngles + [\.armPitch, \.wristHinge, \.hipPitch, \.headPitch] }
    /// Rotations about axes inside the X–Z plane change sign in a mirror.
    private static var mirroredAngles: [WritableKeyPath<BodyState, Double>] {
        [\.armSwing, \.forearmRoll, \.bodyYaw, \.hipYaw, \.hipRoll, \.headYaw, \.headRoll]
    }
    private static var shifts: [WritableKeyPath<BodyState, Vector3>] { [\.handShift, \.hipShift, \.headShift] }
}

struct Pose { var attitude: Quaternion; var position: Vector3 }

extension Double {
    var radians: Double { self * .pi / 180 }
    var degrees: Double { self * 180 / .pi }
}

/// 0 → 1 with zero velocity and acceleration at both ends.
func smoothStep(_ x: Double) -> Double {
    let u = min(1, max(0, x))
    return u * u * u * (10 + u * (6 * u - 15))
}

/// Fifth-order polynomial with prescribed value, velocity and acceleration at both ends.
struct Quintic {
    private let c: [Double], duration: Double

    init(from a: (p: Double, v: Double, a: Double), to b: (p: Double, v: Double, a: Double), duration d: Double) {
        duration = d
        let v0 = a.v * d, a0 = a.a * d * d, v1 = b.v * d, a1 = b.a * d * d
        let dp = b.p - a.p
        c = [a.p, v0, a0 / 2,
             10 * dp - 6 * v0 - 4 * v1 - 1.5 * a0 + 0.5 * a1,
             -15 * dp + 8 * v0 + 7 * v1 + 1.5 * a0 - a1,
             6 * dp - 3 * v0 - 3 * v1 - 0.5 * a0 + 0.5 * a1]
    }

    func value(at t: Double) -> Double {
        let u = min(1, max(0, t / duration))
        return c.reversed().reduce(0) { $0 * u + $1 }
    }
}

/// Back, reverse, accelerate to a velocity peak at the starting angle, decelerate to the finish.
struct StrokeCurve {
    private let start, top, peak: Double
    private let back, down, through: Quintic
    /// rad/s at `peak`.
    let peakVelocity: Double

    init(start: Double, top: Double, peak: Double, end: Double, amplitude: Double) {
        self.start = start; self.top = top; self.peak = peak
        let tb = top - start, td = peak - top, tf = end - peak
        // The arm reverses under continuous acceleration rather than pausing. Bounded so that a very
        // slow backswing stays monotonic.
        let reversal = min(amplitude / (td * td), 12 * amplitude / (tb * tb))
        let velocity = 2 * amplitude / td
        peakVelocity = velocity
        back = Quintic(from: (0, 0, -1.5 * amplitude / (tb * tb)), to: (-amplitude, 0, reversal), duration: tb)
        down = Quintic(from: (-amplitude, 0, reversal), to: (0, velocity, 0), duration: td)
        through = Quintic(from: (0, velocity, 0), to: (velocity * tf / 2.4, 0, 0), duration: tf)
    }

    func value(at t: Double) -> Double {
        if t <= start { return 0 }
        if t <= top { return back.value(at: t - start) }
        if t <= peak { return down.value(at: t - top) }
        return through.value(at: t - peak)
    }
}

/// How the golfer wears the sensors, plus sampling and noise characteristics.
public struct SensorRig: Sendable, Hashable {
    public var hand: Handedness
    public var watchWrist: WristSide
    public var watchCrown: CrownSide
    public var sources: [SensorSource]
    /// Hz per source.
    public var sampleRates: [SensorSource: Double] = [
        .watch: 100, .headphones: 25, .phone: 100, .externalLeadArm: 100, .externalTrailArm: 100]
    /// Where the phone sits. Handed like the golfer; the waistband is at the front, beside the buckle.
    public var phonePlacement = PhonePlacement.leadFrontPocket
    /// Device → pelvis (X forward, Y left, Z up) at address. Default: upright in the pocket, screen outward, leaning back.
    public var phoneMount = Quaternion(angle: 0.25, axis: [0, 1, 0])
        * Quaternion(angle: .pi / 2, axis: [0, 0, 1]) * Quaternion(angle: .pi / 2, axis: [1, 0, 0])
    /// Device → head at address. Default: looking down at the ball by 35°.
    public var headMount = Quaternion(angle: 35 * .pi / 180, axis: [0, 1, 0])
    /// Additional device-frame rotation of a wrist or arm sensor, for loose straps and external IMUs.
    public var armMountOffset = Quaternion.identity
    /// Hand radius around the swing centre, metres.
    public var armRadius = 0.52
    /// White noise, rad/s RMS per axis.
    public var gyroNoise = 0.008
    /// White noise, g RMS per axis.
    public var accelerationNoise = 0.008
    /// Constant gyro error, rad/s, device frame.
    public var gyroBias = Vector3()
    /// Physiological tremor and postural sway, degrees per joint.
    public var tremorDegrees = 0.05
    /// Fusion frames have an arbitrary heading that differs per device. Radians about +Z.
    public var referenceHeadings: [SensorSource: Double] = [
        .watch: 0.7, .headphones: -1.9, .phone: 2.4, .externalLeadArm: -0.4, .externalTrailArm: 1.3]
    public var seed: UInt64

    /// `watchWrist` nil uses the lead wrist.
    public init(hand: Handedness = .right, watchWrist: WristSide? = nil, watchCrown: CrownSide = .right,
                sources: [SensorSource] = [.watch, .headphones, .phone], seed: UInt64 = 1) {
        self.hand = hand
        self.watchWrist = watchWrist ?? hand.leadWrist
        self.watchCrown = watchCrown
        self.sources = sources
        self.seed = seed
    }

    /// Ways a phone ends up in a pocket, as further rotations of the default mount.
    public static let phoneOrientations: [Quaternion] = [
        .identity,
        Quaternion(angle: .pi, axis: [0, 0, 1]), // upside down
        Quaternion(angle: .pi, axis: [0, 1, 0]), // screen toward the leg
        Quaternion(angle: .pi / 2, axis: [0, 0, 1]), // sideways
        Quaternion(angle: 0.6, axis: [0.4, 0.7, -0.6]), // loose and tilted
    ]

    /// The same rig without noise, bias or tremor.
    public var noiseless: SensorRig {
        var rig = self
        rig.gyroNoise = 0; rig.accelerationNoise = 0; rig.gyroBias = .zero; rig.tremorDegrees = 0
        return rig
    }

    public func sampleRate(for source: SensorSource) -> Double { max(1, sampleRates[source] ?? 100) }

    /// Forearm direction at address, 55° below horizontal.
    private static let forearm = Vector3(cos(55.0.radians), 0, -sin(55.0.radians))

    /// Arm sensor convention: +Z out of the display (back of the hand), +X toward the crown.
    private func armMount(_ source: SensorSource) -> Quaternion {
        let isLead: Bool, xTowardHand: Bool
        switch source {
        case .externalLeadArm: (isLead, xTowardHand) = (true, true)
        case .externalTrailArm: (isLead, xTowardHand) = (false, true)
        default: (isLead, xTowardHand) = (watchWrist == hand.leadWrist, (watchWrist == .left) == (watchCrown == .right))
        }
        // The back of the lead hand faces the target at address.
        let z = Vector3(0, (isLead ? 1 : -1) * hand.mirror, 0)
        let x = Self.forearm * (xTowardHand ? 1 : -1)
        return Quaternion(simd_quatd(simd_double3x3(x, simd_cross(z, x), z))) * armMountOffset
    }

    /// World pose of a sensor for a (right-handed) body state.
    func pose(_ source: SensorSource, _ bodyState: BodyState) -> Pose {
        let s = bodyState.mirrored(hand)
        let yaw = Quaternion(angle: s.bodyYaw, axis: [0, 0, 1])
        switch source {
        case .watch, .externalLeadArm, .externalTrailArm:
            let normal = Vector3(sin(s.planeAngle), 0, cos(s.planeAngle))
            let arm = Quaternion(angle: s.armPitch, axis: [0, 1, 0]) * Quaternion(angle: s.armSwing, axis: normal)
            let attitude = yaw * arm * Quaternion(angle: s.forearmRoll, axis: Self.forearm)
                * Quaternion(angle: s.wristHinge, axis: [0, 1, 0]) * armMount(source)
            return Pose(attitude: attitude, position: yaw.act(arm.act(Self.forearm * armRadius) + s.handShift))
        case .phone:
            let hip = Quaternion(angle: s.hipYaw, axis: [0, 0, 1])
            let pocket: Vector3 = switch phonePlacement {
            case .leadFrontPocket: [0.10, 0.12 * hand.mirror, 0]
            case .trailFrontPocket: [0.10, -0.12 * hand.mirror, 0]
            case .waistband: [0.13, 0.05 * hand.mirror, 0.12]
            }
            return Pose(attitude: yaw * hip * Quaternion(angle: s.hipPitch, axis: [0, 1, 0])
                            * Quaternion(angle: s.hipRoll, axis: [1, 0, 0]) * phoneMount,
                        position: yaw.act(hip.act(pocket) + s.hipShift))
        case .headphones:
            let head = Quaternion(angle: s.headYaw, axis: [0, 0, 1]) * Quaternion(angle: s.headPitch, axis: [0, 1, 0])
                * Quaternion(angle: s.headRoll, axis: [1, 0, 0])
            return Pose(attitude: yaw * head * headMount,
                        position: yaw.act(head.act([0, 0.08, 0.05]) + s.headShift))
        }
    }

    /// Small, smooth, never-repeating movement present in every joint.
    private func tremor(at t: Double) -> [Double] {
        guard tremorDegrees > 0 else { return [] }
        var random = SeededGenerator(seed: seed ^ 0x7E3)
        return BodyState.angles.map { _ in
            (0..<3).reduce(0) { sum, band in
                let frequency = random.uniform([0.2...0.6, 1.0...2.0, 5.0...8.0][band])
                return sum + [1.5, 0.6, 0.12][band] * sin(2 * .pi * (frequency * t + random.unit()))
            } * tremorDegrees.radians
        }
    }

    /// Noise-free sample derived from the pose trajectory: gyro from the attitude, acceleration from the position.
    func idealSample(_ source: SensorSource, at t: Double, state: (Double) -> BodyState) -> MotionSample {
        func pose(_ time: Double) -> Pose {
            var s = state(time)
            for (path, value) in zip(BodyState.angles, tremor(at: time)) { s[keyPath: path] += value }
            return self.pose(source, s)
        }
        let h = 1e-3
        let now = pose(t), before = pose(t - h), after = pose(t + h)
        var delta = before.attitude.inverse * after.attitude
        if delta.w < 0 { delta = Quaternion(w: -delta.w, x: -delta.x, y: -delta.y, z: -delta.z) }
        let v = Vector3(delta.x, delta.y, delta.z), sine = simd_length(v)
        let rate = sine > 1e-14 ? v / sine * (2 * atan2(sine, delta.w)) / (2 * h) : .zero
        let acceleration = (after.position - 2 * now.position + before.position) / (h * h * 9.80665)
        let toDevice = now.attitude.inverse
        return MotionSample(
            timestamp: t,
            attitude: (Quaternion(angle: referenceHeadings[source] ?? 0, axis: [0, 0, 1]) * now.attitude).normalized,
            rotationRate: rate, userAcceleration: toDevice.act(acceleration), gravity: toDevice.act([0, 0, -1]))
    }

    /// Sample with noise that depends only on seed, source and index, so any chunking gives the same data.
    func sample(_ source: SensorSource, index: Int, at t: Double, state: (Double) -> BodyState) -> MotionSample {
        var s = idealSample(source, at: t, state: state)
        let lane = UInt64(SensorSource.allCases.firstIndex(of: source)! + 1)
        var random = SeededGenerator(seed: seed &* 0x9E37_79B9 &+ lane << 48 &+ UInt64(bitPattern: Int64(index)) &* 0xD134_2543_DE82_EF95)
        func noise(_ sigma: Double) -> Vector3 {
            sigma > 0 ? Vector3(random.gaussian(), random.gaussian(), random.gaussian()) * sigma : .zero
        }
        s.rotationRate += gyroBias + noise(gyroNoise)
        s.userAcceleration += noise(accelerationNoise)
        return s
    }
}
