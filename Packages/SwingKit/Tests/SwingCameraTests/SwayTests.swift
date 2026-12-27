import Foundation
import SwingCore
import Testing
@testable import SwingCamera

/// A stick golfer who stands tall, takes address and swings. Sideways hip movement is known exactly.
private struct Golfer {
    var hand = Handedness.right
    var fps = 60.0
    var aspect = 9.0 / 16
    var height = 70.0
    /// Nose to ankle in image heights when standing tall.
    var extent = 0.7
    var swayTop = -2.0, swayImpact = 3.0
    /// How far before the hands the hips reach their furthest point, in seconds.
    var hipLead = 0.04
    var back = 0.85, pause = 0.0, down = 0.27
    var armAngle = 150.0
    /// Shape of the backswing: 1 is symmetric, above starts more slowly.
    var skew = 1.0
    var turnTop = 45.0, turnImpact = 35.0
    var jitter = 0.004, outliers = 0.01, dropouts = 0.02
    var seed: UInt64 = 1
    var standsTall = true, walksCloser = false, waggles = false, swings = true
    /// Degrees the camera is off to the side.
    var cameraAngle = 0.0
    var hidden: (PoseJoint, ClosedRange<Double>)?

    var takeaway: Double { 6.5 }
    var top: Double { takeaway + back + pause }
    var impact: Double { top + down }
    private var inch: Double { extent / (0.87 * height) }

    private func ease(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * x * (10 - 15 * x + 6 * x * x) }

    func sway(_ t: Double) -> Double {
        guard swings else { return 0 }
        let furthest = top - hipLead
        if t < furthest { return swayTop * ease((t - takeaway) / (furthest - takeaway)) }
        // Still sliding at impact.
        return swayTop + (swayImpact - swayTop) * ease((t - furthest) / ((impact - furthest) * 1.35)) / ease(1 / 1.35)
    }

    private func angle(_ t: Double) -> Double {
        guard swings else { return 0 }
        if t < takeaway { return waggles && t > 5 && t < 6.2 ? 9 * sin((t - 5) / 1.2 * 4 * .pi) : 0 }
        if t < takeaway + back { return armAngle * ease(pow((t - takeaway) / back, skew)) }
        if t < top { return armAngle }
        let x = (t - top) / down
        // Fastest at impact, then on to the finish.
        if x < 1 { return armAngle * (1 - x + sin(.pi * x) / .pi) }
        return -140 * sin(min(1, (x - 1) / 1.6) * .pi / 2)
    }

    func frames() -> [PoseFrame] {
        var random = Generator(state: seed)
        let side = hand == .right ? 1.0 : -1
        return (0..<Int(9 * fps)).compactMap { n in
            let t = 100 + Double(n) / fps, time = t - 100
            let bend = standsTall ? ease((time - 3.2) / 1.2) : 1
            let zoom = walksCloser ? 1 - 0.12 * (1 - ease((time - 3.2) / 1.4)) : 1
            let k = inch * zoom, middle = 0.5 * aspect, ground = 0.5 - 0.5 * extent * zoom
            let turn = time < top ? -turnTop * ease((time - takeaway) / (top - takeaway)) : -turnTop + (turnTop + turnImpact) * ease((time - top) / down)
            let facing = cos((turn * (swings ? 1 : 0) + cameraAngle) * .pi / 180)
            let a = angle(time) * .pi / 180
            let hipX = sway(time), hipY = (0.48 - 0.02 * bend) * height, lean = 1 - 0.2 * bend
            let shoulderY = hipY + 0.29 * height * lean, noseY = 0.04 * height + 0.87 * height * (1 - 0.12 * bend)
            let arm = 0.36 * height, handX = -arm * sin(a), handY = shoulderY - arm * cos(a)
            var joints: [PoseJoint: (Double, Double)] = [:]
            // Lead side first; the target is on the image right for a right-hander.
            func put(_ left: PoseJoint, _ right: PoseJoint, _ lead: (Double, Double), _ trail: (Double, Double)) {
                joints[hand == .right ? left : right] = lead; joints[hand == .right ? right : left] = trail
            }
            put(.leftHip, .rightHip, (hipX + 0.07 * height * facing, hipY), (hipX - 0.07 * height * facing, hipY))
            put(.leftShoulder, .rightShoulder, (0.11 * height * facing, shoulderY), (-0.11 * height * facing, shoulderY))
            let apart = 1.3 + 8 * (1 - bend)
            put(.leftWrist, .rightWrist, (handX + apart, handY), (handX - apart, handY))
            put(.leftAnkle, .rightAnkle, (0.13 * height, 0.04 * height), (-0.13 * height, 0.04 * height))
            joints[.nose] = (0, noseY)
            var result: [PoseJoint: PosePoint] = [:]
            for joint in PoseJoint.allCases {
                guard let p = joints[joint] else { continue }
                if let hidden, hidden.0 == joint, hidden.1.contains(time) { continue }
                if random.uniform() < dropouts { continue }
                var x = middle + side * p.0 * k + jitter * random.normal(), y = ground + (p.1 - 0.04 * height) * k + jitter * random.normal()
                if random.uniform() < outliers { x += 0.15 * random.normal(); y += 0.15 * random.normal() }
                result[joint] = PosePoint(x: x / aspect, y: y, confidence: 0.8)
            }
            return PoseFrame(timestamp: t, aspectRatio: aspect, joints: result)
        }
    }

    func measure() -> Result<CameraSway, SwayProblem> { SwayAnalyzer.analyze(frames(), heightInches: height, handedness: hand) }
}

private struct Generator {
    var state: UInt64
    mutating func uniform() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
    mutating func normal() -> Double { sqrt(-2 * log(max(uniform(), 1e-12))) * cos(2 * .pi * uniform()) }
}

/// Synthetic poses show that the arithmetic is right. They say nothing about accuracy on a real golfer.
@Suite struct SwayTests {
    private static let count = 96
    private func varied() -> [Golfer] {
        var random = Generator(state: 99), result: [Golfer] = []
        for n in 0..<Self.count {
            var g = Golfer(seed: UInt64(n + 1))
            g.hand = n % 2 == 0 ? .right : .left
            g.fps = n % 4 < 2 ? 60 : 30
            g.aspect = n % 8 < 4 ? 9.0 / 16 : 16.0 / 9
            func pick(_ low: Double, _ high: Double) -> Double { low + (high - low) * random.uniform() }
            g.height = pick(60, 77); g.extent = pick(0.55, 0.8)
            g.swayTop = pick(-5, 2); g.swayImpact = pick(-1, 6); g.hipLead = pick(-0.03, 0.12)
            g.back = pick(0.6, 1.3); g.down = pick(0.2, 0.38); g.pause = n % 5 == 0 ? pick(0, 0.2) : 0
            g.armAngle = pick(100, 165); g.skew = pick(0.8, 1.3); g.turnTop = pick(20, 60); g.turnImpact = pick(5, 50)
            g.waggles = n % 3 == 0
            result.append(g)
        }
        return result
    }

    @Test func knownSwayIsRecovered() throws {
        // Half the frames leave less to average out a joint that jumps.
        for (fps, worst) in [(60.0, 0.8), (30, 1.5)] {
            var top: [Double] = [], impact: [Double] = [], down: [Double] = [], refused = 0, untimed = 0
            for g in varied() where g.fps == fps {
                guard case .success(let sway) = g.measure() else { refused += 1; continue }
                #expect(sway.curve.count == CameraSway.pointCount && abs(sway.curve[0]) < 1.3)
                top.append(abs(sway.top - g.sway(g.top)))
                guard let atImpact = sway.impact, let downswing = sway.downswing else { untimed += 1; continue }
                #expect(abs(sway.inches(at: 10) - atImpact) < 1e-6)
                impact.append(abs(atImpact - g.sway(g.impact)))
                down.append(abs(downswing - g.down))
            }
            func mean(_ e: [Double]) -> Double { e.reduce(0, +) / Double(e.count) }
            #expect(refused <= 1 && untimed <= 2)
            #expect(mean(top) < 0.25 && top.max()! < worst)
            #expect(mean(impact) < 0.25 && impact.max()! < worst)
            #expect(mean(down) < 0.03)
        }
    }

    @Test(arguments: Handedness.allCases, [30.0, 60])
    func noSwayReadsAsNearlyNone(hand: Handedness, fps: Double) throws {
        let sway = try Golfer(hand: hand, fps: fps, swayTop: 0, swayImpact: 0).measure().get()
        let impact = try #require(sway.impact)
        #expect(abs(sway.top) < 0.5 && abs(impact) < 0.5)
        #expect(sway.curve.allSatisfy { abs($0) < 0.7 })
    }

    @Test(arguments: Handedness.allCases)
    func signsPointAtTheTarget(hand: Handedness) throws {
        let sway = try Golfer(hand: hand).measure().get()
        #expect(sway.top < -1.5 && sway.impact! > 2.3)
    }

    @Test func waggleIsNotTheSwing() throws {
        let g = Golfer(waggles: true), sway = try g.measure().get()
        let down = try #require(sway.downswing)
        #expect(abs(sway.backswing - g.back) < 0.2 && abs(down - g.down) < 0.05)
        var only = g
        only.swings = false
        #expect(only.measure() == .failure(.noSwing))
    }

    @Test func hiddenHandsAtImpactLeaveTheTop() throws {
        var g = Golfer(jitter: 0.002)
        var frames = g.frames()
        let gap = (100 + g.impact - 0.09)...(100 + g.impact + 0.09)
        for i in frames.indices where gap.contains(frames[i].timestamp) {
            frames[i].joints[.leftWrist] = nil; frames[i].joints[.rightWrist] = nil
        }
        let sway = try SwayAnalyzer.analyze(frames, heightInches: g.height, handedness: g.hand).get()
        #expect(sway.impact == nil && sway.downswing == nil && abs(sway.top + 2) < 0.6)
        // One hidden wrist is not a gap.
        g.hidden = (.rightWrist, (g.impact - 0.1)...(g.impact + 0.1))
        #expect(try g.measure().get().impact != nil)
    }

    @Test func everyProblemIsNamed() {
        var g = Golfer()
        g.hidden = (.leftAnkle, 0...9)
        #expect(g.measure() == .failure(.notVisible))
        #expect(SwayAnalyzer.analyze([], heightInches: 70, handedness: .right) == .failure(.notVisible))
        #expect(Golfer(fps: 12).measure() == .failure(.tooFewFrames))
        #expect(Golfer(cameraAngle: 80).measure() == .failure(.notFacing))
        #expect(Golfer(standsTall: false).measure() == .failure(.noTallStance))
        // Standing tall further away would give a false scale.
        #expect(Golfer(walksCloser: true).measure() == .failure(.noTallStance))
        #expect(Golfer(swings: false).measure() == .failure(.noSwing))
    }

    @Test func framesLostDuringTheSwingAreNoticed() {
        let g = Golfer(), frames = g.frames().enumerated().filter { i, f in
            !((100 + g.takeaway - 0.05)...(100 + g.impact + 0.1)).contains(f.timestamp) || i % 5 == 0
        }.map(\.element)
        #expect(SwayAnalyzer.analyze(frames, heightInches: g.height, handedness: g.hand) == .failure(.tooFewFrames))
    }
}
