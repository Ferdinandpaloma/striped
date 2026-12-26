import Foundation
import simd
import SwingCore
import Testing
@testable import SwingAnalytics

@Suite struct DetectorTests {
    @Test(arguments: [Handedness.right, .left], [60.0, 100, 200])
    func tempoAcrossShapes(hand: Handedness, rate: Double) throws {
        var random = SeededRandom(7)
        var worst = 0.0, worstImpact = 0.0
        for back in [0.6, 0.8, 1.1] {
            for down in [0.22, 0.28, 0.36] where (1.6...5).contains(back / down) {
                for (i, angle) in [100.0, 140, 180].enumerated() {
                    var shape = SwingShapeFixture.full(hand)
                    shape.back = back; shape.down = down
                    shape.backAngle = deg(angle); shape.plane = deg(40 + 10 * Double(i))
                    shape.onset = i == 1 ? .sine : .minimumJerk
                    let sensor = SensorFixture(rate: rate, mount: random.rotation(), start: 5000)
                    let found = detect(sensor.sample(shape.duration, shape.wrist))
                    #expect(found.count == 1, "back \(back) down \(down) angle \(angle)")
                    guard let t = found.first?.timeline else { continue }
                    #expect(t.isOrdered)
                    worst = max(worst, abs(t.tempoRatio! / shape.tempo - 1))
                    worstImpact = max(worstImpact, abs(t.impact - 5000 - shape.impact))
                }
            }
        }
        #expect(worst < 0.05)
        #expect(worstImpact < 0.015)
    }

    @Test func phoneAloneLeavesChipsAndPuttsToAWristSensor() {
        for stroke in StrokeType.allCases {
            #expect(DetectorConfiguration(source: .phone, stroke: stroke, sensitivity: 1).isEnabled == !stroke.needsWristSensor)
            #expect(DetectorConfiguration(source: .watch, stroke: stroke, sensitivity: 0).isEnabled)
        }
    }

    @Test(arguments: [(StrokeType.pitch, SwingShapeFixture.pitch), (.chip, .chip), (.putt, .putt)])
    func shortGame(stroke: StrokeType, shape: SwingShapeFixture) throws {
        for hand in Handedness.allCases {
            for speed in [0.85, 1, 1.2] {
                var s = shape
                s.hand = hand
                s.back *= speed; s.down *= speed
                let sensor = SensorFixture(mount: Quaternion(angle: 1, axis: Vector3(1, 2, 3)), gyroNoise: 0.01, accelerationNoise: 0.01, seed: 3)
                let found = detect(sensor.sample(s.duration, s.wrist), stroke: stroke)
                #expect(found.count == 1, "\(stroke) \(hand) \(speed)")
                if let t = found.first?.timeline {
                    #expect(abs(t.tempoRatio! / s.tempo - 1) < 0.08, "\(stroke) \(t.tempoRatio!) vs \(s.tempo)")
                }
            }
        }
    }

    /// The second case is several times noisier than a phone or watch; it checks for graceful degradation.
    @Test(arguments: [(0.015, 0.07), (0.05, 0.16)])
    func noiseBiasJitterAndWaggle(noise: Double, tolerance: Double) throws {
        var worst = 0.0
        for seed in 1...12 {
            var random = SeededRandom(UInt64(seed))
            var shape = SwingShapeFixture.full(seed.isMultiple(of: 2) ? .left : .right)
            shape.waggle = seed.isMultiple(of: 3)
            shape.pause = seed.isMultiple(of: 4) ? 0.08 : 0
            let sensor = SensorFixture(mount: random.rotation(), gyroNoise: noise, accelerationNoise: 0.03,
                                       bias: 0.4 * noise * random.vector(), jitter: 0.2, seed: UInt64(seed),
                                       strike: (shape.impact, 6))
            let found = detect(sensor.sample(shape.duration, shape.wrist))
            #expect(found.count == 1)
            let t = try #require(found.first?.timeline)
            #expect(abs(t.impact - shape.impact) < 0.015)
            // During a pause no single instant is the reversal, so any point in it is right.
            let low = shape.back / (shape.pause + shape.down), ratio = try #require(t.tempoRatio)
            worst = max(worst, low / ratio - 1, ratio / shape.tempo - 1)
        }
        #expect(worst < tolerance)
    }

    @Test func boundariesHaveNoFilterLag() throws {
        let shape = SwingShapeFixture.full()
        let t = try #require(detect(SensorFixture().sample(shape.duration, shape.wrist)).first?.timeline)
        #expect(abs(t.takeaway - shape.takeaway) < 0.03)
        #expect(abs(t.top - shape.top) < 0.012)
        #expect(abs(t.impact - shape.impact) < 0.012)
        #expect(t.finish > t.impact && t.finish <= shape.finish + 0.05)
        #expect(t.address < t.takeaway - 0.8)
    }

    @Test func continuousSwingsAreAllFound() {
        let shape = SwingShapeFixture(address: 0.6, after: 0.4)
        // The golfer lowers the club again between swings.
        let cycle = shape.duration + 2
        let samples = SensorFixture(rate: 200).sample(cycle * 8) { t in
            let x = t.truncatingRemainder(dividingBy: cycle)
            if x < shape.duration { return shape.wrist(x) }
            var lower = shape
            lower.address = 0
            let y = (x - shape.duration) / 2
            let q = Quaternion(angle: shape.followAngle * (1 - y * y * (3 - 2 * y)), axis: shape.axis)
            return (q, .zero)
        }
        #expect(detect(samples).count == 8)
    }

    @Test(arguments: 1...3)
    func walkingAndHandlingAreIgnored(seed: Int) {
        let id = UInt64(seed), amplitude = deg([15, 25, 42][seed - 1])
        let walk = Nuisance.walking(minutes: 3, amplitude: amplitude, cadence: 0.8 + 0.1 * Double(seed), seed: id)
        let hips = Nuisance.walking(minutes: 3, amplitude: amplitude, cadence: 0.9, seed: id + 10, hip: true)
        let handling = Nuisance.handling(minutes: 4, maximumAngle: deg(60 + 30 * Double(seed)), seed: id)
        for stroke in StrokeType.allCases {
            #expect(detect(walk, stroke: stroke).isEmpty, "walk \(stroke)")
            #expect(detect(handling, stroke: stroke).isEmpty, "handling \(stroke)")
            #expect(detect(hips, source: .phone, stroke: stroke).isEmpty, "phone walk \(stroke)")
            #expect(detect(handling, source: .phone, stroke: stroke).isEmpty, "phone handling \(stroke)")
        }
    }

    @Test func truncatedSwingsAreRejected() {
        let shape = SwingShapeFixture.full()
        // Backswing only, then a slow return.
        let abandoned = SensorFixture().sample(6) { t in
            if t < shape.top { return shape.wrist(t) }
            let x = min(1, (t - shape.top) / 1.6)
            return (Quaternion(angle: -shape.backAngle * (1 - x * x * (3 - 2 * x)), axis: shape.axis), .zero)
        }
        #expect(detect(abandoned).isEmpty)
        // Downswing checked before the ball.
        let checked = SensorFixture().sample(5) { t in
            if t < shape.top { return shape.wrist(t) }
            let x = min(1, (t - shape.top) / 0.35)
            return (Quaternion(angle: -shape.backAngle * (1 - 0.9 * x * x * (3 - 2 * x)), axis: shape.axis), .zero)
        }
        #expect(detect(checked).isEmpty)
        // Recording ends mid-downswing.
        let cut = SensorFixture().sample(shape.impact - 0.05, shape.wrist)
        #expect(detect(cut).isEmpty)
    }

    @Test func phoneDetectsFullSwingWithLowerConfidence() throws {
        for hand in Handedness.allCases {
            let shape = SwingShapeFixture.full(hand)
            let sensor = SensorFixture(mount: Quaternion(angle: 1.4, axis: Vector3(1, 0.2, 0)), gyroNoise: 0.02, accelerationNoise: 0.02)
            let hip = try #require(detect(sensor.sample(shape.duration) { shape.hip($0) }, source: .phone).first)
            let wrist = try #require(detect(sensor.sample(shape.duration, shape.wrist)).first)
            #expect(hip.confidence < wrist.confidence)
            #expect(hip.timeline.isOrdered)
            #expect(abs(hip.timeline.impact - shape.impact) < 0.1)
        }
    }

    @Test func survivesBadInput() throws {
        let shape = SwingShapeFixture.full()
        var samples = SensorFixture().sample(shape.duration, shape.wrist)
        for i in stride(from: 5, to: samples.count, by: 23) { samples[i].rotationRate.x = .nan }
        samples[40].attitude = Quaternion(w: 0, x: 0, y: 0, z: 0)
        samples[41].timestamp = .infinity
        samples = samples.flatMap { [$0, $0] } // duplicates
        // Rate halves for the second part.
        samples = samples.enumerated().filter { $0.offset < 500 || $0.offset % 4 < 2 }.map(\.element)
        let t = try #require(detect(samples).first?.timeline)
        #expect(abs(t.tempoRatio! / shape.tempo - 1) < 0.08)

        // Dropouts inside the swing lower confidence, long gaps abandon it.
        let clean = SensorFixture().sample(shape.duration, shape.wrist)
        let gap = clean.filter { !(shape.top - 0.3...shape.top - 0.2).contains($0.timestamp) }
        let degraded = try #require(detect(gap).first)
        #expect(degraded.confidence < detect(clean)[0].confidence)
        #expect(detect(clean.filter { !(shape.top - 0.1...shape.impact).contains($0.timestamp) }).isEmpty)
    }

    @Test func memoryIsBoundedAndPhasesProgress() {
        var detector = SwingDetector(source: .watch, stroke: .full, sensitivity: 0.5)
        for s in SensorFixture(rate: 800).sample(20, { _ in (.identity, .zero) }) { _ = detector.process(s) }
        #expect(detector.bufferedSampleCount <= Int(9.1 / 0.0039))

        let shape = SwingShapeFixture.full()
        var seen: [SwingPhase] = []
        detector.reset()
        for s in SensorFixture().sample(shape.duration, shape.wrist) {
            _ = detector.process(s)
            if let p = detector.currentPhase, seen.last != p { seen.append(p) }
        }
        #expect(seen.first == .address)
        for p in [SwingPhase.takeaway, .backswing, .downswing, .followThrough, .finish] { #expect(seen.contains(p), "\(p) in \(seen)") }
    }

    @Test func sensitivityMovesThresholds() {
        let strict = DetectorConfiguration(source: .watch, stroke: .full, sensitivity: 0)
        let loose = DetectorConfiguration(source: .watch, stroke: .full, sensitivity: 1)
        #expect(strict.minimumPeakRate > loose.minimumPeakRate)
        #expect(strict.minimumBackswingRotation > loose.minimumBackswingRotation)
        var slow = SwingShapeFixture.full()
        slow.back = 1.5; slow.down = 0.6; slow.backAngle = deg(110); slow.roll = 0
        let samples = SensorFixture().sample(slow.duration, slow.wrist)
        #expect(detect(samples, sensitivity: 0).isEmpty)
        #expect(detect(samples, sensitivity: 1).count == 1)
    }
}
