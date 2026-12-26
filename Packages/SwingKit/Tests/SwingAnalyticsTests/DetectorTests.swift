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

    /// Samples of a full swing, with the detector's decisions.
    private func decisions(_ samples: [MotionSample], configuration: DetectorConfiguration = .init(source: .watch, stroke: .full, sensitivity: 0.5))
        -> (swings: Int, events: [DetectionEvent]) {
        var detector = SwingDetector(source: .watch, configuration: configuration)
        let swings = samples.compactMap { detector.process($0) }.count
        let events = detector.takeEvents()
        #expect(detector.takeEvents().isEmpty)
        return (swings, events)
    }

    @Test func explainsRejectedSwings() throws {
        let shape = SwingShapeFixture.full()
        let good = SensorFixture().sample(shape.duration, shape.wrist)
        #expect(decisions(good).events.isEmpty)

        var slow = shape
        slow.back = 1.2; slow.down = 0.5; slow.backAngle = deg(100); slow.followAngle = deg(100); slow.roll = 0
        let gentle = decisions(SensorFixture().sample(slow.duration, slow.wrist))
        #expect(gentle.swings == 0)
        let event = try #require(gentle.events.first)
        #expect(gentle.events.count == 1 && event.kind == .rejected && event.source == .watch && event.reason == "peakRate")
        #expect(event.value! < event.limit! && event.limit == 7)
        #expect(abs(event.time - slow.impact) < 0.1)

        // Each limit reports itself.
        func reason(_ edit: (inout DetectorConfiguration) -> Void) -> String? {
            var c = DetectorConfiguration(source: .watch, stroke: .full, sensitivity: 0.5)
            edit(&c)
            return decisions(good, configuration: c).events.first?.reason
        }
        #expect(reason { $0.tempoRatio = 1...2 } == "tempoRatio")
        #expect(reason { $0.minimumPeakRatio = 4 } == "peakRatio")
        #expect(reason { $0.minimumForwardRotationRatio = 3 } == "forwardRotation")
        #expect(reason { $0.minimumBackswingRotation = 4 } == "backswingRotation")
        #expect(reason { $0.minimumPlanarity = 1 } == "planarity")

        // A long gap in the downswing.
        let holed = decisions(good.filter { !(shape.impact - 0.02...shape.impact + 0.25).contains($0.timestamp) })
        #expect(holed.swings == 0 && holed.events.map(\.reason) == ["gap"])
    }

    @Test func eventsStayFewAndSmall() {
        // Trivial movement says nothing, and walking is one stretch of movement, not one event per step.
        #expect(decisions(SensorFixture(gyroNoise: 0.02).sample(20) { t in
            (Quaternion(angle: 0.15 * sin(2 * t), axis: Vector3(0, 1, 0)), .zero)
        }).events.isEmpty)
        let putting = DetectorConfiguration(source: .watch, stroke: .putt, sensitivity: 0.5)
        let walk = Nuisance.walking(minutes: 3, amplitude: deg(25), cadence: 0.9, seed: 4)
        #expect(decisions(walk, configuration: putting).events.count <= 10) // nine stops
        let handling = decisions(Nuisance.handling(minutes: 10, maximumAngle: deg(90), seed: 5), configuration: putting)
        #expect(handling.events.count <= SwingDetector.maximumEvents)
        #expect(handling.events.allSatisfy { ($0.value ?? 0).isFinite && ($0.limit ?? 0).isFinite && $0.reason != nil })
    }

    @Test func tuningIsAppliedAndClamped() throws {
        let analyzer = SwingAnalyzer()
        func configuration(_ club: Club, source: SensorSource = .watch, _ edit: (inout DetectorTuning) -> Void) throws -> DetectorConfiguration {
            var s = settings(), tuning = DetectorTuning()
            edit(&tuning)
            s.detectorTuning[club.stroke.rawValue] = tuning
            return try #require(analyzer.makeDetector(source: source, club: club, settings: s) as? SwingDetector).configuration
        }
        let normal = try configuration(.iron) { _ in }
        let eased = try configuration(.iron) { $0.peakRateScale = 0.8; $0.minimumPeakRatio = 1.1; $0.maximumSettleFraction = 0.9 }
        #expect(abs(eased.minimumPeakRate - 0.8 * normal.minimumPeakRate) < 1e-9 && eased.minimumPeakRatio == 1.1 && eased.maximumSettleFraction == 0.9)
        #expect(eased.minimumPlanarity == normal.minimumPlanarity)
        let wild = try configuration(.iron) {
            $0.peakRateScale = -3; $0.minimumPeakRatio = .nan; $0.minimumPlanarity = 40; $0.maximumAddressRateFraction = 0
        }
        #expect(wild.minimumPeakRate == 0.5 * normal.minimumPeakRate && wild.minimumPeakRatio == normal.minimumPeakRatio)
        #expect(wild.minimumPlanarity == 0.95 && wild.maximumAddressRateFraction == 0.1)
        // Tuning cannot switch on a stroke the phone cannot see, and does not leak to other strokes.
        #expect(try !configuration(.putter, source: .phone) { $0.peakRateScale = 0.5 }.isEnabled)
    }

    /// A punch stops soon after the ball; a checked swing stops at it.
    @Test func heldOffFinishesCount() {
        for hand in Handedness.allCases {
            var punch = SwingShapeFixture.full(hand)
            punch.followAngle = deg(60)
            #expect(detect(SensorFixture().sample(punch.duration, punch.wrist)).count == 1)
        }
    }

    @Test(arguments: [50.0, 100, 200])
    func pausesRehearsalsAndDoubleHits(rate: Double) throws {
        for (stroke, base) in [(StrokeType.full, SwingShapeFixture.full()), (.pitch, .pitch), (.chip, .chip), (.putt, .putt)] {
            for pause in [0.3, 0.8] {
                var shape = base
                shape.pause = pause
                let t = try #require(detect(SensorFixture(rate: rate, gyroNoise: 0.005).sample(shape.duration, shape.wrist), stroke: stroke).first?.timeline,
                                     "\(stroke) \(pause)")
                // The pause belongs to the backswing; any moment in it may be the top.
                #expect(t.top > shape.takeaway + shape.back - 0.05 && t.top < shape.top + 0.02, "\(stroke) \(pause)")
                #expect(abs(t.impact - shape.impact) < 0.02)
            }
        }
        // No ball: same timing, nothing at impact. Two contacts 20 ms apart: still one swing.
        let shape = SwingShapeFixture.full(), sensor = SensorFixture(rate: rate, gyroNoise: 0.005, strike: (shape.impact, 6))
        var hits = sensor.sample(shape.duration, shape.wrist)
        for i in hits.indices where abs(hits[i].timestamp - shape.impact - 0.02) < 0.5 / rate { hits[i].userAcceleration += Vector3(5, 0, 3) }
        let rehearsal = SensorFixture(rate: rate, gyroNoise: 0.005).sample(shape.duration, shape.wrist)
        for samples in [hits, rehearsal] {
            let found = detect(samples)
            #expect(found.count == 1)
            #expect(abs(try #require(found.first).timeline.impact - shape.impact) < 0.025)
        }
    }

    /// Lost samples must not pass for contact, and a gap over the top must cost confidence because tempo hangs on it.
    @Test func missingSamplesAroundKeyMoments() throws {
        let shape = SwingShapeFixture.full()
        let clean = SensorFixture(gyroNoise: 0.01, accelerationNoise: 0.01).sample(shape.duration, shape.wrist)
        for seed in 1...20 {
            var random = SeededRandom(UInt64(seed))
            let t = try #require(detect(clean.filter { _ in Double.random(in: 0...1, using: &random) > 0.3 }).first?.timeline)
            #expect(abs(t.impact - shape.impact) < 0.02, "seed \(seed)")
        }
        func confidence(_ center: Double) throws -> Double {
            try #require(detect(clean.filter { abs($0.timestamp - center) > 0.05 }).first).confidence
        }
        #expect(try confidence(shape.top) < 0.6 * confidence(shape.top - 0.4))
    }

    /// Nothing but odd input: no crash and no swing.
    @Test func numericEdgeCases() {
        let zero = MotionSample(timestamp: 0, attitude: .identity, rotationRate: .zero, userAcceleration: .zero, gravity: .zero)
        var spikes = SensorFixture().sample(6) { _ in (.identity, .zero) }
        for i in stride(from: 100, to: 600, by: 90) { spikes[i].rotationRate = Vector3(0, 0, i.isMultiple(of: 180) ? 60 : -60) }
        for stroke in StrokeType.allCases {
            #expect(detect([], stroke: stroke).isEmpty && detect([zero, zero, zero], stroke: stroke).isEmpty)
            #expect(detect(spikes, stroke: stroke).isEmpty)
        }
        // Every phase at one instant, with and without data around it.
        let line = SwingTimeline(address: 1, takeaway: 1, backswing: 1, top: 1, transition: 1, downswing: 1, impact: 1, followThrough: 1, finish: 1)
        let still = SensorFixture().sample(3) { _ in (.identity, .zero) }
        for samples in [[], still, spikes, [zero]] {
            let result = SwingAnalyzer().analyze(DetectedSwing(source: .watch, timeline: line, confidence: 0.5),
                                                 capture: MotionCapture(streams: [.watch: samples, .phone: samples, .headphones: samples]),
                                                 context: AnalysisContext(club: .iron, settings: settings()))
            #expect(result.metrics.allSatisfy { $0.value.isFinite && $0.confidence.isFinite } && result.confidence.isFinite)
            #expect(!result.metrics.contains { $0.kind == .tempoRatio } && result.path == nil)
        }
    }
}
