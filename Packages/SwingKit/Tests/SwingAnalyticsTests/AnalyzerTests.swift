import Foundation
import simd
import SwingCore
import Testing
@testable import SwingAnalytics

@Suite struct SignalTests {
    @Test func zeroLagFilterKeepsTimingAndRemovesNoise() {
        let dt = 0.01
        let clean = (0..<400).map { Vector3(sin(2 * .pi * 1.5 * Double($0) * dt), 0, 0) }
        let noisy = clean.enumerated().map { $1 + Vector3(0.3 * sin(2 * .pi * 40 * Double($0) * dt + 0.3), 0, 0) }
        let output = Signal.zeroLagLowPass(noisy, cutoff: 10, interval: dt)
        for i in 50..<350 { #expect(abs(output[i].x - clean[i].x) < 0.02) }
    }

    @Test func resampleSlerpsShortGapsAndStopsAtLongOnes() {
        let samples = [0.0, 0.01, 0.02, 0.06, 0.07, 1.0, 1.01].map { t in
            MotionSample(timestamp: t, attitude: Quaternion(angle: 10 * t, axis: Vector3(0, 0, 1)), rotationRate: Vector3(0, 0, 10),
                         userAcceleration: .zero, gravity: Vector3(0, 0, -1))
        }
        let output = Signal.resample(samples, interval: 0.005, maxGap: 0.1)
        #expect(output.last!.timestamp <= 0.0701)
        for s in output { #expect(abs(s.attitude.twist(about: Vector3(0, 0, 1)) - 10 * s.timestamp) < 1e-6) }
        #expect(Signal.gaps(in: samples).count == 2)
    }

    @Test func qualityCountsMissingSamples() throws {
        let full = SensorFixture().sample(2) { _ in (.identity, .zero) }
        let q = try #require(Signal.quality(source: .watch, samples: full, window: 0.5...1.5, clockUncertainty: 0))
        #expect(q.completeness > 0.98 && abs(q.sampleRate - 100) < 1)
        let holed = full.filter { !(0.8...1.1).contains($0.timestamp) }
        let h = try #require(Signal.quality(source: .watch, samples: holed, window: 0.5...1.5, clockUncertainty: 0))
        #expect(abs(h.completeness - 0.7) < 0.03 && abs(h.largestGap - 0.32) < 0.02)
        #expect(Signal.quality(source: .watch, samples: full, window: 5...6, clockUncertainty: 0) == nil)
    }

    @Test func framesAndIntegration() {
        var random = SeededRandom(5)
        for _ in 0..<50 {
            let q = random.rotation()
            let body = Signal.deviceToBody(addressAttitude: q)
            let up = q.inverse.act(Vector3(0, 0, 1))
            #expect(simd_distance(body.act(up), Vector3(0, 0, 1)) < 1e-9)
            // The heading of the reference frame must not matter.
            let turned = Signal.deviceToBody(addressAttitude: Quaternion(angle: 1.3, axis: Vector3(0, 0, 1)) * q)
            #expect(turned.angle(to: body) < 1e-6)
            let v = 0.9 * simd_normalize(random.vector())
            #expect(simd_distance(Quaternion(angle: 0.9, axis: v).rotationVector, v) < 1e-9)
        }
        let area = Signal.integrate(Array(repeating: Vector3(1, 2, 3), count: 101), interval: 0.01).last!
        #expect(simd_distance(area, Vector3(1, 2, 3)) < 1e-9)
        #expect([3.0, -3.0, -2.9].unwrapped().last! > 3)
    }

    @Test func planeFit() throws {
        let q = Quaternion(angle: 0.8, axis: Vector3(1, 0.3, 0))
        let points = (0..<30).map { q.act(Vector3(cos(Double($0) / 10), sin(Double($0) / 10), 0)) + Vector3(1, 2, 3) }
        let normal = try #require(fittedPlane(points)).normal
        #expect(abs(abs(simd_dot(normal, q.act(Vector3(0, 0, 1)))) - 1) < 1e-6)
        #expect(fittedPlane((0..<10).map { Vector3(Double($0), 0, 0) }) == nil)
    }
}

@Suite struct AnalyzerTests {
    struct Setup {
        var hand = Handedness.right
        var watch = SensorFixture(mount: .identity)
        var phone = SensorFixture(mount: Quaternion(angle: 1.4, axis: Vector3(1, 0.2, 0)), seed: 2)
        var head = SensorFixture(rate: 25, seed: 3)
        var lead = 0.06
        var offsets: [SensorSource: ClockOffset] = [.watch: ClockOffset(offset: 0, uncertainty: 0.003)]
        var calibrations: [SensorSource: SensorCalibration] = [:]
        var edit: (inout UserSettings) -> Void = { _ in }
        var shape: (inout SwingShapeFixture) -> Void = { _ in }

        func run(_ sources: Set<SensorSource> = [.watch, .phone, .headphones],
                 change: (inout MotionCapture) -> Void = { _ in }) throws -> SwingAnalysis {
            var shape = SwingShapeFixture.full(hand)
            self.shape(&shape)
            var capture = MotionCapture()
            // The watch X axis lies along the forearm.
            let arm = simd_normalize(Vector3(0, 0, -1) + shape.axis.z * shape.axis)
            var watch = watch
            watch.mount = Quaternion(simd_quatd(from: Vector3(1, 0, 0), to: arm)) * watch.mount
            capture.streams[.watch] = watch.sample(shape.duration, shape.wrist)
            capture.streams[.phone] = phone.sample(shape.duration) { shape.hip($0, lead: lead) }
            // Looking down at the ball; the fixture nods about the reference X axis, so X is the ear axis.
            var head = head
            head.mount = Quaternion(angle: -0.6, axis: Vector3(1, 0, 0)) * head.mount
            capture.streams[.headphones] = head.sample(shape.duration) { shape.head($0) }
            let detector: SensorSource = sources.contains(.watch) ? .watch : .phone
            let swing = try #require(detect(capture[detector], source: detector).first)
            capture.streams = capture.streams.filter { sources.contains($0.key) }
            change(&capture)
            var s = settings(hand)
            edit(&s)
            return SwingAnalyzer().analyze(swing, capture: capture, context: AnalysisContext(
                club: .iron, settings: s, calibrations: calibrations, clockOffsets: offsets))
        }
    }

    @Test func producesEverythingFromThreeSensorsAndMirrors() throws {
        let right = try Setup().run(), left = try Setup(hand: .left).run()
        #expect(Set(right.metrics.map(\.kind)) == Set(MetricKind.allCases))
        #expect(Set(right.metrics.map(\.kind)).count == right.metrics.count)
        for m in right.metrics {
            let other = try #require(left.metrics.first { $0.kind == m.kind })
            #expect(abs(m.value - other.value) <= max(0.03 * abs(m.value), 0.6), "\(m.kind) \(m.value) \(other.value)")
            #expect(m.value.isFinite && (0...1).contains(m.confidence))
        }
        func value(_ k: MetricKind) -> Double { right.metrics.first { $0.kind == k }!.value }
        let shape = SwingShapeFixture.full()
        #expect(abs(value(.tempoRatio) / shape.tempo - 1) < 0.05)
        #expect(abs(value(.swingPlaneAngle) - 50) < 2)
        #expect(value(.planeDeviation) < 3)
        #expect(abs(value(.hipTurnBackswing) - 42) < 2)
        #expect(value(.hipTurnDownswing) > 42)
        #expect(abs(value(.wristRotationBackswing) - 40) < 5)
        // Peak speed is 2 × angle / time × radius at impact.
        #expect(abs(value(.peakWristSpeed) - 2 * shape.backAngle / shape.down * 0.62) < 0.6)
        #expect(value(.hipToWristLag) > 20)
        // The fixture turns the head 12° and nods it 5° by the top.
        #expect(abs(value(.headYawRange) - 12) < 0.7)
        #expect(abs(value(.headPitchRange) - 5) < 0.7)
        #expect(value(.headRollRange) < 1)
        for kind in [MetricKind.downswingDuration, .swingDuration, .tempoRatio, .peakWristSpeed, .hipSwayIndicator] {
            #expect(right.metrics.first { $0.kind == kind }!.provenance == .estimated)
        }
    }

    /// Known rotations, both hands, and the watch worn with X toward the hand or the elbow.
    @Test(arguments: Handedness.allCases, [-25.0, 0, 20])
    func forearmRollAtImpactHasOneSign(hand: Handedness, roll: Double) throws {
        for mount in [Quaternion.identity, Quaternion(angle: .pi, axis: Vector3(0, 1, 0))] {
            var setup = Setup(hand: hand, shape: { $0.impactRoll = deg(roll) })
            setup.watch.mount = mount
            let m = try #require(try setup.run().metrics.first { $0.kind == .wristRotationAtImpact })
            // 4° is what an impact estimate a few milliseconds off costs.
            #expect(abs(m.value - roll) < 4, "\(m.value)")
            #expect(m.provenance == .estimated)
        }
    }

    @Test(arguments: Handedness.allCases)
    func forearmSpeedAtImpactMatchesTheMotion(hand: Handedness) throws {
        for release in [40.0, 90, 130] {
            let setup = Setup(hand: hand, shape: { $0.roll = deg(release) })
            var shape = SwingShapeFixture.full(hand)
            shape.roll = deg(release)
            let before = shape.wrist(shape.impact - 0.005).0, after = shape.wrist(shape.impact + 0.005).0
            let arm = simd_normalize(Vector3(0, 0, -1) + shape.axis.z * shape.axis)
            let expected = abs((before.inverse * after).twist(about: arm)).degrees / 0.01
            let m = try #require(try setup.run().metrics.first { $0.kind == .forearmSpeedAtImpact })
            #expect(abs(m.value - expected) < 0.1 * expected, "\(m.value) \(expected)")
        }
    }

    @Test(arguments: Handedness.allCases)
    func hipCurveFollowsTheTurn(hand: Handedness) throws {
        let setup = Setup(hand: hand), shape = SwingShapeFixture.full(hand), result = try setup.run()
        let curve = try #require(result.hipTurn)
        func metric(_ k: MetricKind) throws -> Double { try #require(result.metrics.first { $0.kind == k }).value }
        #expect(abs(curve.value(at: 1) - (try metric(.hipTurnAtImpact))) < 1)
        #expect(abs(curve.value(at: 0)) < 2)
        #expect(abs(Double(curve.degrees.min()!) + (try metric(.hipTurnBackswing))) < 2)
        // Halfway through as well, against the motion that made the samples.
        let halfway = shape.takeaway + (shape.impact - shape.takeaway) / 2
        let expected = hand.mirror * shape.hip(halfway, lead: setup.lead).0.twist(about: Vector3(0, 0, 1)).degrees
        #expect(abs(curve.value(at: 0.5) - expected) < 4, "\(expected)")
        #expect(HipTurnCurve(degrees: [1, 2]) == nil && HipTurnCurve(degrees: Array(repeating: .nan, count: 32)) == nil)
    }

    @Test(arguments: Handedness.allCases)
    func balanceAndHipsAtImpact(hand: Handedness) throws {
        func value(_ a: SwingAnalysis, _ k: MetricKind) throws -> Double { try #require(a.metrics.first { $0.kind == k }).value }
        let short = try Setup(hand: hand, shape: { $0.followAngle = deg(75) }).run()
        #expect(abs(try value(short, .strokeBalance) - 0.5) < 0.06)
        for lead in [0.0, 0.06] {
            var setup = Setup(hand: hand)
            setup.lead = lead
            let shape = SwingShapeFixture.full(hand), q = shape.hip(shape.impact, lead: lead).0
            let expected = hand.mirror * q.twist(about: Vector3(0, 0, 1)).degrees
            #expect(abs(try value(setup.run(), .hipTurnAtImpact) - expected) < 4, "\(expected)")
        }
        // Without a live address there is nothing to compare impact with.
        let late = try Setup(hand: hand).run { c in
            c.streams[.watch] = c[.watch].filter { $0.timestamp > 1.62 }
            c.streams[.phone] = c[.phone].filter { $0.timestamp > 1.62 }
        }
        #expect(!late.metrics.contains { $0.kind == .wristRotationAtImpact || $0.kind == .hipTurnAtImpact })
    }

    @Test(arguments: Handedness.allCases)
    func pathSketches(hand: Handedness) throws {
        for (stroke, base) in [(StrokeType.full, SwingShapeFixture.full(hand)), (.pitch, .pitch), (.chip, .chip), (.putt, .putt)] {
            var shape = base
            shape.hand = hand
            let samples = SensorFixture(mount: Quaternion(angle: 1, axis: Vector3(1, 2, 3)), gyroNoise: 0.01, accelerationNoise: 0.01)
                .sample(shape.duration, shape.wrist)
            let swing = try #require(detect(samples, stroke: stroke).first)
            let club: Club = [.full: .iron, .pitch: .pitch, .chip: .chip, .putt: .putter][stroke]!
            let path = try #require(SwingAnalyzer().analyze(swing, capture: MotionCapture(streams: [.watch: samples]),
                                                            context: AnalysisContext(club: club, settings: settings(hand))).path)
            #expect(path.x.count == PathSketch.maximumPoints)
            // Toward the target through impact, away from it at first, and up at both ends, for either hand.
            #expect(path.x[path.impact + 1] > path.x[path.impact - 1], "\(stroke)")
            #expect(path.x[path.top / 2] < path.x[0])
            #expect(path.y[path.top] > path.y[0] && path.y.last! > path.y[path.impact])
            // Back at the ball, within a tenth of the arc.
            let size = path.x.max()! - path.x.min()!
            #expect(hypot(path.x[path.impact], path.y[path.impact]) < 0.1 * size, "\(stroke)")
            // An arm's length turned through the backswing angle.
            let expected = Float(0.62 * 2 * sin(shape.backAngle / 2))
            #expect(abs(hypot(path.x[path.top], path.y[path.top]) / expected - 1) < 0.15, "\(stroke)")
        }
        #expect(try Setup(hand: hand).run([.phone]).path == nil)
    }

    @Test func omitsWhatSensorsCannotSupport() throws {
        let watch = try Setup().run([.watch])
        #expect(watch.metrics.allSatisfy { $0.kind.group == .tempo || $0.kind.group == .wrist })
        let phone = try Setup().run([.phone])
        #expect(phone.metrics.allSatisfy { $0.kind.group == .tempo || $0.kind.group == .hip })
        #expect(phone.confidence < watch.confidence)
        #expect(phone.quality.map(\.source) == [.phone])
        // Nothing but the timeline survives an empty capture.
        let empty = try Setup().run([.watch]) { $0.streams = [:] }
        #expect(empty.metrics.allSatisfy { $0.kind.group == .tempo } && empty.quality.isEmpty)
    }

    @Test func confidenceFallsForEachReason() throws {
        let base = try Setup().run()
        func confidence(_ a: SwingAnalysis, _ k: MetricKind) -> Double { a.metrics.first { $0.kind == k }?.confidence ?? 0 }

        let wrongWrist = try Setup(edit: { $0.watchWrist = .right }).run()
        #expect(confidence(wrongWrist, .peakWristAngularVelocity) < confidence(base, .peakWristAngularVelocity))
        let clock = try Setup(offsets: [.watch: ClockOffset(offset: 0, uncertainty: 0.06)]).run()
        #expect(confidence(clock, .hipToWristLag) < 0.4 * confidence(base, .hipToWristLag))
        let gap = try Setup().run { c in
            c.streams[.phone] = c[.phone].filter { !(1.7...1.85).contains($0.timestamp) }
        }
        #expect(confidence(gap, .hipTurnBackswing) < confidence(base, .hipTurnBackswing))
        #expect(confidence(gap, .headYawRange) == confidence(base, .headYawRange))
        let poor = SensorCalibration(source: .phone, date: .now, addressAttitude: .identity, deviceToBody: .identity,
                                     gyroBias: .zero, stillness: 0.2, quality: 0.1)
        let badCalibration = try Setup(calibrations: [.phone: poor]).run()
        #expect(confidence(badCalibration, .hipTurnBackswing) < confidence(base, .hipTurnBackswing))
        let pocket = try Setup(edit: { $0.phonePlacement = .trailFrontPocket }).run()
        #expect(confidence(pocket, .hipTurnBackswing) < confidence(base, .hipTurnBackswing))
    }

    @Test func gyroBiasIsRemovedAndMountingDoesNotMatter() throws {
        let clean = try Setup().run()
        var random = SeededRandom(4)
        // Rotating about X keeps the forearm axis convention.
        var tilted = Setup()
        tilted.watch.mount = Quaternion(angle: 1.1, axis: Vector3(1, 0, 0))
        tilted.watch.bias = Vector3(0.03, -0.02, 0.02)
        tilted.phone.mount = random.rotation()
        let other = try tilted.run()
        for kind in [MetricKind.peakWristAngularVelocity, .wristRotationBackswing, .swingPlaneAngle, .hipTurnBackswing, .peakWristSpeed] {
            let a = clean.metrics.first { $0.kind == kind }!.value, b = other.metrics.first { $0.kind == kind }!.value
            #expect(abs(a - b) < max(0.02 * a, 1.2), "\(kind) \(a) \(b)")
        }
    }

    @Test func storedCalibrationReplacesMissingAddress() throws {
        let attitude = Quaternion(angle: -0.6, axis: Vector3(1, 0, 0))
        let stored = SensorCalibration(source: .headphones, date: .now, addressAttitude: attitude, deviceToBody: .identity,
                                       gyroBias: .zero, stillness: 0.01, quality: 0.9)
        func late(_ c: inout MotionCapture) { c.streams[.headphones] = c[.headphones].filter { $0.timestamp > 1.62 } }
        let with = try Setup(calibrations: [.headphones: stored]).run(change: late)
        let without = try Setup().run(change: late)
        #expect(with.metrics.contains { $0.kind == .headPitchRange })
        // Heading from an earlier session means nothing, so yaw stays unavailable.
        #expect(!with.metrics.contains { $0.kind == .headYawRange })
        #expect(!without.metrics.contains { $0.kind == .headPitchRange })
    }

    @Test func handPathLooksLikeASwing() throws {
        let shape = SwingShapeFixture.full()
        let samples = SensorFixture(gyroNoise: 0.01, accelerationNoise: 0.01).sample(shape.duration, shape.wrist)
        let swing = try #require(detect(samples).first?.timeline)
        let path = estimatedHandPath(swing: swing, samples: samples, settings: settings())
        #expect(path.count > 80)
        #expect(path.allSatisfy { abs(simd_length($0.position) - 0.62) < 1e-6 })
        // Drawn so the hands move toward +X through impact, at the bottom of the arc.
        let nearImpact = path.filter { abs($0.timestamp - swing.impact) < 0.03 }
        #expect(nearImpact.last!.position.x - nearImpact.first!.position.x > 0.5)
        #expect(nearImpact.last!.position.z < path.map(\.position.z).min()! + 0.12)
        let downswing = path.filter { $0.timestamp > swing.top && $0.timestamp < swing.impact }
        #expect(downswing.allSatisfy { simd_distance($0.position, $0.planePosition) < 0.12 })
        #expect(Set(path.map(\.phase)).isSuperset(of: [.backswing, .downswing, .followThrough]))
        #expect(estimatedHandPath(swing: swing, samples: [], settings: settings()).isEmpty)
    }
}

@Suite struct CalibrationTests {
    let analyzer = SwingAnalyzer()

    @Test func findsBiasAndTilt() throws {
        var random = SeededRandom(9)
        let q = random.rotation(), bias = Vector3(0.02, -0.01, 0.015)
        let sensor = SensorFixture(gyroNoise: 0.01, accelerationNoise: 0.01, bias: bias)
        let c = try analyzer.calibrate(source: .watch, samples: sensor.sample(2) { _ in (q, .zero) })
        #expect(simd_distance(c.gyroBias, bias) < 0.003)
        #expect(c.addressAttitude.angle(to: q) < 0.001)
        #expect(simd_distance(c.deviceToBody.act(q.inverse.act(Vector3(0, 0, 1))), Vector3(0, 0, 1)) < 1e-6)
        #expect(c.quality > 0.7)
        let shaky = try analyzer.calibrate(source: .watch, samples: SensorFixture(gyroNoise: 0.06).sample(2) { _ in (q, .zero) })
        #expect(shaky.quality < c.quality)
    }

    @Test func forgivesSettlingAtTheStart() throws {
        let samples = SensorFixture(gyroNoise: 0.005).sample(2.4) { t in
            (Quaternion(angle: 0.4 * pow(max(0, 1 - t / 0.8), 3), axis: Vector3(1, 0, 0)), .zero)
        }
        #expect(try analyzer.calibrate(source: .phone, samples: samples).quality > 0.7)
    }

    @Test func explainsFailures() {
        func message(_ samples: [MotionSample]) -> String {
            do { _ = try analyzer.calibrate(source: .watch, samples: samples); return "" } catch { return error.localizedDescription }
        }
        #expect(message([]).contains("No motion data"))
        #expect(message(SensorFixture().sample(0.3) { _ in (.identity, .zero) }).contains("Not enough"))
        #expect(message(SensorFixture().sample(2) { t in
            (Quaternion(angle: 0.3 * sin(5 * t), axis: Vector3(1, 1, 0)), .zero)
        }).contains("Hold still"))
        var weightless = SensorFixture().sample(2) { _ in (.identity, .zero) }
        for i in weightless.indices { weightless[i].gravity = .zero }
        #expect(message(weightless).contains("which way is up"))
    }
}
