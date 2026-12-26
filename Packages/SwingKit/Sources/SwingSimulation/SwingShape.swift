import Foundation
import simd
import SwingCore

/// The movement of one stroke. Angles in degrees, durations in seconds.
///
/// Model limits: impact is the instant of peak wrist speed, and the hands travel in one plane.
public struct SwingShape: Sendable, Hashable {
    public var stroke: StrokeType
    /// Stillness before takeaway.
    public var addressHold = 1.0
    public var backswing: Double
    public var downswing: Double
    public var followThrough: Double
    public var finishHold = 0.8
    /// Return to the address position after the finish.
    public var recovery = 1.8
    /// Arm rotation in the hand plane from address to top.
    public var armSwing: Double
    /// Rotation about the forearm from address to top.
    public var forearmRoll: Double
    /// Inclination of the hand plane from horizontal.
    public var planeAngle: Double
    public var hipTurn: Double
    /// Hips reverse and peak ahead of the wrist by these fractions of the downswing.
    public var hipReversalLead = 0.22, hipPeakLead = 0.30
    /// Metres away from and then toward the target.
    public var hipSway: Double
    /// Head yaw at the top; half of it remains at impact.
    public var headTurn: Double
    /// Head turn toward the target after impact, when the golfer looks up.
    public var headRelease: Double
    /// Peak ball-strike vibration at the wrist, g. Zero for a practice swing.
    public var impactShock: Double

    public init(club: Club) { self.init(stroke: club.stroke, club: club) }

    public init(stroke: StrokeType) { self.init(stroke: stroke, club: nil) }

    private init(stroke: StrokeType, club: Club?) {
        self.stroke = stroke
        switch stroke {
        case .full:
            let (arm, roll, plane, back): (Double, Double, Double, Double) = switch club {
            case .driver: (140, 70, 46, 0.86)
            case .fairwayWood: (138, 69, 49, 0.84)
            case .hybrid: (134, 67, 52, 0.82)
            case .wedge: (120, 60, 59, 0.76)
            default: (130, 65, 55, 0.80)
            }
            (armSwing, forearmRoll, planeAngle, backswing) = (arm, roll, plane, back)
            (downswing, followThrough) = (0.265, 0.42)
            (hipTurn, hipSway, headTurn, headRelease, impactShock) = (45, 0.05, 6, 35, 3)
        case .pitch:
            (armSwing, forearmRoll, planeAngle) = (75, 28, 60)
            (backswing, downswing, followThrough) = (0.65, 0.26, 0.40)
            (hipTurn, hipSway, headTurn, headRelease, impactShock) = (22, 0.02, 3, 15, 1.5)
        case .chip:
            (armSwing, forearmRoll, planeAngle) = (35, 8, 63)
            (backswing, downswing, followThrough) = (0.50, 0.25, 0.35)
            (hipTurn, hipSway, headTurn, headRelease, impactShock) = (9, 0.01, 1.5, 4, 0.6)
        case .putt:
            (armSwing, forearmRoll, planeAngle) = (14, 1, 70)
            (backswing, downswing, followThrough) = (0.60, 0.30, 0.45)
            (hipTurn, hipSway, headTurn, headRelease, impactShock) = (1, 0.002, 0.5, 1, 0.1)
        }
        if stroke == .chip || stroke == .putt { finishHold = 0.5; recovery = 1.0 }
    }

    /// Natural swing-to-swing variation. `spread` is the relative standard deviation.
    public func varied(spread: Double = 0.03, using random: inout SeededGenerator) -> SwingShape {
        var shape = self
        for path in [\SwingShape.backswing, \.downswing, \.followThrough, \.armSwing, \.forearmRoll, \.hipTurn, \.headTurn] {
            shape[keyPath: path] *= 1 + spread * min(2.5, max(-2.5, random.gaussian()))
        }
        shape.planeAngle += 40 * spread * min(2.5, max(-2.5, random.gaussian()))
        return shape
    }

    /// The same movement taking `backswing` + `downswing` = `duration` seconds in the given ratio.
    public func tempo(_ ratio: Double, duration: Double? = nil) -> SwingShape {
        var shape = self
        let total = duration ?? backswing + downswing
        shape.downswing = total / (1 + ratio)
        shape.backswing = total - shape.downswing
        shape.followThrough *= shape.downswing / downswing
        return shape
    }

    /// Above 1 is quicker, with the same angles.
    public func speed(_ factor: Double) -> SwingShape {
        var shape = self
        shape.backswing /= factor
        shape.downswing /= factor
        shape.followThrough /= factor
        return shape
    }

    /// A shorter swing at the same tempo: 0.5 takes the arms back half as far.
    public func partial(_ fraction: Double) -> SwingShape {
        var shape = self
        for path in [\SwingShape.armSwing, \.forearmRoll, \.hipTurn, \.hipSway, \.headTurn, \.headRelease] { shape[keyPath: path] *= fraction }
        return shape
    }

    /// A rehearsal without a ball.
    public var practice: SwingShape {
        var shape = self
        shape.impactShock = 0
        return shape
    }

    /// Element length including address hold, finish hold and recovery.
    public var totalDuration: Double { addressHold + backswing + downswing + followThrough + finishHold + recovery }

    /// Ground truth for an element starting at `start`.
    public func timeline(start: TimeInterval = 0) -> SwingTimeline {
        let takeaway = start + addressHold, top = takeaway + backswing, impact = top + downswing
        return SwingTimeline(address: start, takeaway: takeaway, backswing: takeaway + 0.15 * backswing, top: top,
                             transition: top, downswing: top + 0.2 * downswing, impact: impact,
                             followThrough: impact + 0.05 * followThrough, finish: impact + followThrough)
    }

    func state(at t: Double) -> BodyState {
        let line = timeline()
        var s = BodyState()
        s.planeAngle = planeAngle.radians
        guard t > line.takeaway else { return s }

        func curve(_ amplitude: Double, reversalLead: Double = 0, peakLead: Double = 0) -> Double {
            StrokeCurve(start: line.takeaway, top: line.top - reversalLead, peak: line.impact - peakLead,
                        end: line.finish, amplitude: amplitude.radians).value(at: t)
        }
        s.armSwing = curve(armSwing)
        s.forearmRoll = curve(forearmRoll)
        s.hipYaw = curve(hipTurn, reversalLead: hipReversalLead * downswing, peakLead: hipPeakLead * downswing)

        let back = smoothStep((t - line.takeaway) / backswing)
        let down = smoothStep((t - line.top) / (downswing + 0.1))
        let after = smoothStep((t - line.impact - 0.05) / followThrough)
        s.headYaw = headTurn.radians * (-back + 0.5 * down) + (headRelease * after).radians
        s.headPitch = (0.35 * headTurn * back - 0.5 * headTurn * down - 0.4 * headRelease * after).radians
        s.headRoll = 0.4 * headTurn.radians * (back - 0.5 * down)
        s.headShift = Vector3(0, 0.3 * hipSway * (2 * down - back), 0)
        s.hipRoll = 0.1 * hipTurn.radians * (back - 1.5 * down)
        s.hipPitch = -0.08 * hipTurn.radians * down
        s.hipShift = Vector3(0, hipSway * (2.4 * down - 0.5 * back), 0)

        if t > line.impact, impactShock > 0 {
            let frequency = 2 * Double.pi * 35, x = (t - line.impact) / 0.015
            let displacement = impactShock * 9.80665 / (frequency * frequency) * x * x * exp(2 - 2 * x)
            s.handShift = Vector3(0.6, 0.2, 0.77) * displacement * sin(frequency * (t - line.impact))
        }
        let recovering = smoothStep((t - line.finish - finishHold) / recovery)
        return recovering > 0 ? s.scaled(by: 1 - recovering) : s
    }
}

/// Non-swing activity seen at a range.
public enum Distractor: String, Sendable, Hashable, CaseIterable {
    case walking, waggle, pickingUpBall, equipmentAdjustment, fidgeting, gesture
    /// A backswing abandoned halfway and returned slowly to address.
    case abortedBackswing
    /// Spinning the grip in the fingers.
    case clubTwirl
    /// Rubbing the club face with a towel.
    case wipingClub
    /// Raising the wrist and turning it to read the watch.
    case checkingWatch

    public var typicalDuration: Double {
        switch self {
        case .walking: 6
        case .waggle: 2.5
        case .pickingUpBall: 4
        case .equipmentAdjustment: 5
        case .fidgeting: 5
        case .gesture: 3
        case .abortedBackswing: 3
        case .clubTwirl: 2
        case .wipingClub: 5
        case .checkingWatch: 3.5
        }
    }

    func state(at t: Double, duration: Double, seed: UInt64) -> BodyState {
        var random = SeededGenerator(seed: seed)
        let strength = random.uniform(0.85...1.15), phase = random.uniform(0...(2 * .pi)), pace = random.uniform(0.9...1.1)
        let ramp = min(0.5, duration / 4)
        let envelope = smoothStep(t / ramp) * smoothStep((duration - t) / ramp)
        func wave(_ hz: Double, _ offset: Double = 0) -> Double { sin(2 * .pi * hz * pace * t + phase + offset) }
        /// Raised between two fractions of the duration.
        func plateau(_ rise: Double) -> Double { smoothStep(t / rise) * smoothStep((duration - t) / rise) }
        var s = BodyState()
        switch self {
        case .walking:
            s.armPitch = 24.0.radians * wave(0.95)
            s.forearmRoll = 8.0.radians * wave(0.95, 1)
            s.hipPitch = 20.0.radians * wave(0.95, .pi)
            s.hipYaw = 6.0.radians * wave(0.95, 0.5)
            s.headPitch = -25.0.radians + 1.5.radians * wave(1.9)
            let bounce = Vector3(0, 0, 0.018 * wave(1.9))
            s.handShift = bounce; s.hipShift = bounce; s.headShift = bounce
            s = s.scaled(by: strength * envelope)
            s.bodyYaw = 70.0.radians * plateau(min(1.2, duration / 2))
        case .waggle:
            s.armSwing = -7.0.radians * (1 + wave(1.3))
            s.wristHinge = 14.0.radians * wave(1.3, 0.8)
            s.forearmRoll = 6.0.radians * wave(1.3, 1.5)
            s.hipYaw = 2.0.radians * wave(0.65)
            s = s.scaled(by: strength * envelope)
        case .pickingUpBall:
            let bend = plateau(duration * 0.4)
            s.hipPitch = 55.0.radians * bend * strength
            s.headPitch = 30.0.radians * bend
            s.armPitch = 15.0.radians * bend
            s.forearmRoll = 45.0.radians * bend
            s.handShift = Vector3(0.15, 0, -0.45) * bend
            s.headShift = Vector3(0.35, 0, -0.45) * bend
        case .equipmentAdjustment:
            s.armPitch = -50.0.radians
            s.forearmRoll = 40.0.radians * wave(0.8) + 15.0.radians * wave(1.7, 2)
            s.wristHinge = 15.0.radians * wave(1.2, 1)
            s.headYaw = 12.0.radians * wave(0.3)
            s = s.scaled(by: strength * envelope)
        case .fidgeting:
            s.forearmRoll = 6.0.radians * wave(0.5)
            s.armSwing = 3.0.radians * wave(0.4, 1)
            s.hipYaw = 4.0.radians * wave(0.3)
            s.hipShift = Vector3(0, 0.02 * wave(0.3), 0)
            s.headYaw = 15.0.radians * wave(0.25, 2)
            s = s.scaled(by: strength * envelope)
        case .gesture:
            let raise = plateau(0.45)
            s.armPitch = -85.0.radians * strength * raise
            s.forearmRoll = 25.0.radians * wave(1.8) * raise
            s.headYaw = 30.0.radians * raise
            s.bodyYaw = 25.0.radians * raise
        case .abortedBackswing:
            let back = smoothStep(t / (0.3 * duration)) * smoothStep((duration - t) / (0.55 * duration))
            s.armSwing = -60.0.radians * strength * back
            s.forearmRoll = -28.0.radians * strength * back
            s.hipYaw = -18.0.radians * strength * back
        case .clubTwirl:
            s.forearmRoll = 35.0.radians * wave(1.6)
            s.wristHinge = 20.0.radians * wave(1.6, .pi / 2)
            s = s.scaled(by: strength * envelope)
        case .wipingClub:
            s.armPitch = -30.0.radians
            s.armSwing = 9.0.radians * wave(2.2)
            s.wristHinge = 12.0.radians * wave(2.2, 0.6)
            s.headPitch = -10.0.radians
            s.handShift = Vector3(0, 0.06 * wave(2.2), 0)
            s = s.scaled(by: strength * envelope)
        case .checkingWatch:
            let raise = plateau(0.6)
            s.armPitch = -60.0.radians * strength * raise
            s.forearmRoll = 75.0.radians * strength * raise
            s.headPitch = 8.0.radians * raise
        }
        return s
    }
}
