import Foundation
import Testing
import simd
import SwingCore
@testable import SwingSimulation

@Suite struct SwingScenarioTests {
    private static let clubs: [Club] = [.driver, .iron, .wedge, .pitch, .chip, .putter]

    @Test(arguments: [Handedness.right, .left])
    func gyroGravityAndAttitudeAgree(hand: Handedness) {
        var rig = SensorRig(hand: hand, sources: SensorSource.allCases).noiseless
        rig.sampleRates = Dictionary(uniqueKeysWithValues: SensorSource.allCases.map { ($0, 200) })
        let capture = SwingScenario(club: .driver, rig: rig).generate().capture
        for source in SensorSource.allCases {
            let samples = capture[source]
            #expect(samples.count > 1000)
            var q = samples[0].attitude, worst = 0.0, worstGravity = 0.0
            for (a, b) in zip(samples, samples.dropFirst()) {
                let rate = (a.rotationRate + b.rotationRate) / 2
                q = q * Quaternion(angle: simd_length(rate) * (b.timestamp - a.timestamp), axis: rate)
                worst = max(worst, q.angle(to: b.attitude))
                worstGravity = max(worstGravity, simd_distance(b.attitude.act(b.gravity), [0, 0, -1]))
            }
            #expect(worst.degrees < 1, "\(source) integrated gyro drifted \(worst.degrees)°")
            #expect(worstGravity < 1e-9)
        }
    }

    /// Integrating world acceleration twice returns the wrist to its starting point.
    @Test func accelerationIntegratesToAClosedPath() {
        var rig = SensorRig(sources: [.watch]).noiseless
        rig.sampleRates[.watch] = 1000
        let samples = SwingScenario(club: .iron, rig: rig).generate().capture[.watch]
        var velocity = Vector3(), position = Vector3(), farthest = 0.0
        for s in samples {
            velocity += s.attitude.act(s.userAcceleration) * 9.80665 / 1000
            position += velocity / 1000
            farthest = max(farthest, simd_length(position))
        }
        #expect(simd_length(velocity) < 0.05 && simd_length(position) < 0.05)
        #expect(farthest > 0.7 && farthest < 1.2)
    }

    @Test(arguments: [Handedness.right, .left])
    func backswingDirectionFollowsConvention(hand: Handedness) {
        let result = SwingScenario(club: .iron, hand: hand).generate()
        let phone = result.capture[.phone]
        let address = phone.first!.attitude
        let hipTop = phone.min { abs($0.timestamp - result.timeline.top + 0.06) < abs($1.timestamp - result.timeline.top + 0.06) }!
        let yaw = (hipTop.attitude * address.inverse).twist(about: [0, 0, 1]).degrees * hand.mirror
        #expect(yaw < -40 && yaw > -52)
    }

    @Test(arguments: clubs)
    func magnitudesAreRealistic(club: Club) throws {
        let truth = SwingScenario(club: club).generate().truth, v = truth.expected
        #expect(truth.timeline.isOrdered)
        let wrist = try #require(v[.peakWristAngularVelocity]), hip = try #require(v[.hipTurnBackswing])
        let ranges: (ClosedRange<Double>, ClosedRange<Double>) = switch club.stroke {
        case .full: (900...1500, 40...50)
        case .pitch: (400...900, 15...30)
        case .chip: (150...400, 5...15)
        case .putt: (50...150, 0...2)
        }
        #expect(ranges.0.contains(wrist), "\(club) wrist \(wrist)")
        #expect(ranges.1.contains(hip), "\(club) hip \(hip)")
        #expect(try #require(v[.headYawRange]) < 10)
        #expect(try #require(v[.peakWristSpeed]) < 12)
        if club.stroke == .full {
            #expect((30...120).contains(try #require(v[.hipToWristLag])))
            #expect((5...30).contains(try #require(v[.peakWristAcceleration])))
        }
    }

    @Test func impactIsThePeakAndTopTheReversal() {
        let result = SwingScenario(club: .driver).generate()
        let watch = result.capture[.watch], t = result.timeline
        let peak = watch.max { $0.rotationRateMagnitude < $1.rotationRateMagnitude }!
        #expect(abs(peak.timestamp - t.impact) <= 0.011)
        let slowest = watch.filter { $0.timestamp > t.backswing && $0.timestamp < t.impact }
            .min { $0.rotationRateMagnitude < $1.rotationRateMagnitude }!
        #expect(abs(slowest.timestamp - t.top) <= 0.011)
        let still = watch.filter { $0.timestamp < t.takeaway }
        #expect(still.map(\.rotationRateMagnitude).max()!.degrees < 5)
    }

    @Test func sameSeedSameData() {
        func make(_ seed: UInt64) -> MotionCapture { SwingScenario(club: .iron, seed: seed).generate().capture }
        #expect(make(3) == make(3))
        #expect(make(3) != make(4))
    }

    @Test(arguments: Distractor.allCases)
    func distractorsStartAndEndAtAddress(kind: Distractor) {
        let session = SimulatedSession(rig: SensorRig().noiseless, elements: [.still(1), .distractor(kind), .still(1)])
        let recording = session.generate()
        #expect(recording.distractors.count == 1 && recording.swings.isEmpty)
        let watch = recording.capture[.watch]
        #expect(watch.first!.attitude.angle(to: watch.last!.attitude) < 1e-6)
        let peak = watch.map(\.rotationRateMagnitude).max()!.degrees
        #expect(peak > 5 && peak < 700, "\(kind) \(peak)°/s")
        #expect(watch.map(\.accelerationMagnitude).max()! < 4)
    }
}

@Suite struct DegradationTests {
    private let capture = SwingScenario(club: .iron, rig: SensorRig(sources: [.watch, .phone])).generate().capture

    @Test func faultsAffectOnlyTheirSource() {
        let count = capture[.watch].count
        let dropped = capture.applying([.droppedSamples(.watch, fraction: 0.2)])
        #expect(abs(Double(dropped[.watch].count) / Double(count) - 0.8) < 0.06)
        #expect(dropped[.phone] == capture[.phone])

        let window = 1_002.0...1_003.0
        #expect(!capture.applying([.disconnection(.watch, window)])[.watch].contains { window.contains($0.timestamp) })

        let drifted = capture.applying([.clockError(.watch, offset: 0.05, driftPPM: 1000)])[.watch]
        let first = drifted.first!.timestamp - capture[.watch].first!.timestamp
        let last = drifted.last!.timestamp - capture[.watch].last!.timestamp
        #expect(abs(first - 0.05) < 1e-9 && abs(last - 0.05 - 1e-3 * (capture[.watch].last!.timestamp - 1000)) < 1e-9)

        let jittered = capture.applying([.timestampJitter(.watch, 0.004)])[.watch].map(\.timestamp)
        #expect(jittered == jittered.sorted() && jittered != capture[.watch].map(\.timestamp))
    }

    @Test func batchesCoverEverySampleOnceAndScramblingRepeats() {
        let batches = capture.batches(sessionID: UUID())
        #expect(batches.filter { $0.source == .watch }.flatMap(\.samples) == capture[.watch])
        #expect(batches.allSatisfy { $0.isSimulated })
        let scrambled = batches.scrambled(duplicates: 0.3, reordered: 0.3)
        #expect(scrambled.count > batches.count && Set(scrambled) == Set(batches))
        #expect(scrambled.filter { $0.source == .watch }.map(\.sequence) != scrambled.filter { $0.source == .watch }.map(\.sequence).sorted())
    }
}

@Suite struct VariationTests {
    @Test func shapesDoWhatTheirNamesSay() throws {
        let base = SwingShape(club: .iron)
        func truth(_ shape: SwingShape) -> GroundTruthSwing {
            SimulatedSession(rig: SensorRig(sources: [.watch]), elements: [.still(1), .swing(shape), .still(1)]).generate().swings[0]
        }
        let normal = truth(base), fast = truth(base.speed(1.25)), half = truth(base.partial(0.5)), tempo = truth(base.tempo(4, duration: 1.2))
        #expect(abs(try #require(fast.timeline.tempoRatio) - normal.timeline.tempoRatio!) < 1e-9)
        #expect(abs(fast.timeline.swingDuration * 1.25 - normal.timeline.swingDuration) < 1e-9)
        #expect(abs(try #require(tempo.timeline.tempoRatio) - 4) < 1e-9 && abs(tempo.timeline.swingDuration - 1.2) < 1e-9)
        let ratio = half.expected[.peakWristAngularVelocity]! / normal.expected[.peakWristAngularVelocity]!
        #expect((0.45...0.55).contains(ratio) && abs(half.expected[.hipTurnBackswing]! / normal.expected[.hipTurnBackswing]! - 0.5) < 0.02)
        #expect(truth(base.practice).expected[.peakWristAcceleration]! <= normal.expected[.peakWristAcceleration]!)
    }

    /// However the phone sits, turning the body looks the same in the reference frame.
    @Test(arguments: SensorRig.phoneOrientations, PhonePlacement.allCases)
    func phoneOrientationDoesNotChangeTheTurn(orientation: Quaternion, placement: PhonePlacement) {
        var rig = SensorRig(sources: [.phone]).noiseless
        rig.sampleRates[.phone] = 50
        rig.phonePlacement = placement
        rig.phoneMount = rig.phoneMount * orientation
        let samples = SwingScenario(club: .iron, rig: rig).generate().capture[.phone], address = samples[0].attitude
        let turn = samples.map { ($0.attitude * address.inverse).twist(about: [0, 0, 1]).degrees }.min()!
        #expect(abs(turn + 45) < 1.5)
        #expect(samples.allSatisfy { simd_distance($0.attitude.act($0.gravity), [0, 0, -1]) < 1e-9 })
    }

    @Test func clockStepsRepeatsAndOutages() {
        let capture = SwingScenario(club: .iron, rig: SensorRig(sources: [.watch, .phone])).generate().capture
        let stepped = capture.applying([.clockStep(.watch, at: 1_003, by: -0.5)])[.watch]
        #expect(zip(stepped, capture[.watch]).allSatisfy { $0.timestamp == $1.timestamp - ($1.timestamp >= 1_003 ? 0.5 : 0) })
        let repeated = capture.applying([.duplicatedSamples(.watch, fraction: 0.3)])[.watch]
        #expect(repeated.count > capture[.watch].count && Set(repeated) == Set(capture[.watch]))

        let batches = capture.batches(sessionID: UUID()), late = batches.delayed(.watch, during: 1_002...1_004)
        #expect(late.count == batches.count && late != batches && late.filter { $0.source == .phone } == batches.filter { $0.source == .phone })
        #expect(late.filter { $0.source == .watch } == batches.filter { $0.source == .watch }) // late, but still in order
    }
}

/// A clock the test moves by hand.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 50_000
    var now: TimeInterval { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }
}

@Suite struct SimulatedSensorsTests {
    private let clock = ManualClock()

    private func config(_ club: Club = .iron, hand: Handedness = .right) -> WatchSessionConfig {
        var settings = UserSettings()
        settings.handedness = hand
        settings.watchWrist = hand.leadWrist
        return WatchSessionConfig(sessionID: UUID(), startDate: Date(), club: club, settings: settings)
    }

    private func sources() -> [SimulatedMotionSource] {
        SimulatedSensors.makeSources(seed: 9, now: { [clock] in clock.now }).map { $0 as! SimulatedMotionSource }
    }

    private func run(_ sources: [SimulatedMotionSource], seconds: Double) {
        for _ in 0..<Int((seconds / 0.25).rounded()) { clock.advance(0.25); sources.forEach { $0.emit() } }
    }

    /// `Broadcaster` buffers, so everything sent can be read after stopping.
    private func drain(_ stream: AsyncStream<MotionBatch>) async -> [MotionBatch] {
        let task = Task { var all: [MotionBatch] = []; for await b in stream { all.append(b) }; return all }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        return await task.value
    }

    /// Peaks above 700°/s, at least 3 s apart.
    private func swingTimes(_ samples: [MotionSample]) -> [TimeInterval] {
        var peaks: [MotionSample] = []
        for s in samples where s.rotationRateMagnitude.degrees > 700 {
            if let last = peaks.last, s.timestamp - last.timestamp < 3 {
                if s.rotationRateMagnitude > last.rotationRateMagnitude { peaks[peaks.count - 1] = s }
            } else { peaks.append(s) }
        }
        return peaks.map(\.timestamp)
    }

    @Test func makesThreeLabelledSources() async {
        let made = SimulatedSensors.makeSources()
        #expect(made.map(\.source) == [.watch, .headphones, .phone])
        for source in made {
            var statuses = source.statusUpdates().makeAsyncIterator()
            let status = await statuses.next()
            #expect(status?.isSimulated == true && status?.state == .ready && status?.name?.contains("Simulated") == true)
        }
    }

    @Test func sharedSwingsArriveOnScheduleWithoutDrift() async throws {
        let all = sources(), streams = all.map { $0.batches() }, config = config(), begin = clock.now
        for s in all { try await s.start(config) }
        run(all, seconds: 40)
        for s in all { await s.stop() }
        var byName: [SensorSource: [MotionSample]] = [:]
        for (source, stream) in zip(all, streams) {
            let batches = await drain(stream)
            #expect(batches.allSatisfy { $0.isSimulated && $0.sessionID == config.sessionID })
            #expect(batches.map(\.sequence) == Array(0..<batches.count))
            byName[source.source] = batches.flatMap(\.samples)
        }
        let watch = byName[.watch]!
        #expect(watch.count == 4001 && byName[.headphones]!.count == 1001)
        #expect(zip(watch, watch.dropFirst()).allSatisfy { abs($1.timestamp - $0.timestamp - 0.01) < 1e-6 })
        let swings = swingTimes(watch)
        #expect(swings.count >= 4 && swings.count <= 6)
        #expect(abs(swings[0] - begin - 5.07) < 0.3) // takeaway at 4 s
        for (a, b) in zip(swings, swings.dropFirst()) { #expect((6.5...9.5).contains(b - a)) }
        for swing in swings { // hips peak just before the wrist
            let hips = byName[.phone]!.filter { abs($0.timestamp - swing) < 0.4 }
            let peak = hips.max { $0.rotationRateMagnitude < $1.rotationRateMagnitude }!
            #expect((0.02...0.15).contains(swing - peak.timestamp))
        }
    }

    @Test func pauseLeavesAGapAndResumeStartsAtAddress() async throws {
        let all = sources(), stream = all[0].batches(), config = config()
        for s in all { try await s.start(config) }
        run(all, seconds: 5) // mid-swing
        for s in all { await s.pause() }
        let paused = clock.now
        run(all, seconds: 20)
        for s in all { await s.resume() }
        let resumed = clock.now
        run(all, seconds: 6)
        for s in all { await s.stop() }
        let samples = await drain(stream).flatMap(\.samples)
        #expect(!samples.contains { $0.timestamp > paused + 1e-6 && $0.timestamp <= resumed })
        let after = samples.filter { $0.timestamp > resumed }
        #expect(after.count == 600)
        #expect(after.prefix(250).allSatisfy { $0.rotationRateMagnitude.degrees < 5 })
        #expect(swingTimes(after).count == 1)
    }

    @Test func restartReplaysFromTheBeginningAndHonoursClub() async throws {
        let all = sources(), stream = all[0].batches()
        for club in [Club.iron, .iron, .putter] {
            let config = config(club)
            for s in all { try await s.start(config) }
            run(all, seconds: 8)
            for s in all { await s.stop() }
            clock.advance(100)
        }
        let batches = await drain(stream)
        var runs: [[MotionSample]] = []
        for batch in batches {
            if batch.sequence == 0 { runs.append([]) }
            runs[runs.count - 1] += batch.samples
        }
        #expect(runs.count == 3)
        #expect(runs[0].map(\.rotationRate) == runs[1].map(\.rotationRate))
        #expect(runs[2].map(\.rotationRateMagnitude).max()!.degrees < 200)
    }

    @Test func longSuspensionIsSkippedNotBackfilled() async throws {
        let source = sources()[0], stream = source.batches()
        try await source.start(config())
        clock.advance(3600)
        source.emit()
        await source.stop()
        #expect(await drain(stream).flatMap(\.samples).count <= 12)
    }
}
