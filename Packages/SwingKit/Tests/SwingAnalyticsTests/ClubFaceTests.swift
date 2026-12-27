import Foundation
import SwingCore
import Testing
@testable import SwingAnalytics

@Suite struct ClubFaceTests {
    private func swing(_ roll: Double?, _ line: StartLine? = nil, speed: Double? = 1_000, day: Double = 0) -> SwingRecord {
        var metrics: [Metric] = []
        func add(_ kind: MetricKind, _ value: Double?) {
            if let value { metrics.append(Metric(kind: kind, value: value, provenance: .estimated, confidence: 0.5, sources: [.watch])) }
        }
        add(.wristRotationAtImpact, roll); add(.forearmSpeedAtImpact, speed)
        return SwingRecord(sessionID: UUID(), index: 1, date: Date(timeIntervalSince1970: day * 86_400), club: .iron,
                           timeline: SwingTimeline(address: 0, takeaway: 1, backswing: 1.2, top: 1.8, transition: 1.8, downswing: 1.9, impact: 2.1, followThrough: 2.2, finish: 2.5),
                           metrics: metrics, quality: [], confidence: 0.9, startLine: line)
    }

    /// Marks around a square of 8°, with open 20° one way and closed 20° the other.
    private func marks(_ hand: Handedness, square: Double = 8, gap: Double = 20, each: Int = 4) -> [SwingRecord] {
        let open: StartLine = hand == .right ? .right : .left, closed: StartLine = hand == .right ? .left : .right
        return (0..<each).flatMap { i -> [SwingRecord] in
            let wobble = [-2.0, 1, 2, -1][i % 4]
            return [swing(square + wobble, .straight), swing(square - gap + wobble, open), swing(square + gap + wobble, closed)]
        }
    }

    /// Roll is positive toward closed for either hand; which way the ball starts is mirrored.
    @Test(arguments: Handedness.allCases)
    func callsFollowTheMarks(hand: Handedness) throws {
        let calibration = FaceCalibration(marks(hand), handedness: hand)
        #expect(calibration.state == .ready && calibration.shots == 12 && calibration.straight == 4 && calibration.side == 4)
        func call(_ roll: Double, count: Int = 1) throws -> FaceEstimate {
            try #require(calibration.estimate((0..<count).map { _ in swing(roll) }))
        }
        #expect(try call(30) == FaceEstimate(call: .closed, isCalibrated: true))
        #expect(try call(-14) == FaceEstimate(call: .open, isCalibrated: true))
        #expect(try call(8) == FaceEstimate(call: .square, isCalibrated: true), "8° is this golfer's square, not closed")
        // On the boundary there is no answer, however many swings are averaged.
        for count in [1, 50] { #expect(try call(18, count: count) == FaceEstimate(doubt: .tooClose, isCalibrated: true)) }
        // The other hand's directions contradict the rotation.
        let reversed = FaceCalibration(marks(hand), handedness: hand == .right ? .left : .right)
        #expect(reversed.state == .disagrees && reversed.estimate([swing(30)]) == FaceEstimate(doubt: .marksDisagree, isCalibrated: false))
    }

    @Test func fastForearmsMakeSingleSwingsUnsureButNotAverages() throws {
        let calibration = FaceCalibration(marks(.right, gap: 14), handedness: .right)
        #expect(calibration.estimate([swing(8, speed: 200)])?.call == .square)
        #expect(calibration.estimate([swing(8, speed: 1_800)])?.call == nil)
        #expect(calibration.estimate((0..<10).map { _ in swing(8, speed: 1_800) })?.call == .square)
        // Swings without their own speed count as fast.
        #expect(calibration.estimate([swing(8, speed: nil)])?.call == nil)
        #expect(calibration.estimate([swing(nil)]) == nil && calibration.estimate([]) == nil)
    }

    @Test func withoutEnoughMarksOnlyLargeRotationsAreCalled() {
        for few in [[], Array(marks(.right).prefix(9)), (0..<12).map { _ in swing(8, .straight) }] {
            let calibration = FaceCalibration(few, handedness: .right)
            #expect(calibration.state == .needsMarks)
            #expect(calibration.estimate([swing(0)]) == FaceEstimate(doubt: .tooClose, isCalibrated: false), "Square is not known yet")
            #expect(calibration.estimate([swing(-40)]) == FaceEstimate(call: .open, isCalibrated: false))
            #expect(calibration.estimate([swing(40)]) == FaceEstimate(call: .closed, isCalibrated: false))
        }
    }

    @Test func onlyUsableRecentMarksCount() {
        var practice = marks(.right)
        for i in practice.indices { practice[i].isPracticeSwing = true }
        #expect(FaceCalibration(practice + [swing(nil, .left), swing(.nan, .left)], handedness: .right).shots == 0)
        // An old grip with another square has been replaced.
        let old = marks(.right, square: -30, each: 14), new = marks(.right, each: 14).map { var s = $0; s.date = Date(timeIntervalSince1970: 1e6); return s }
        let calibration = FaceCalibration(old + new, handedness: .right)
        #expect(calibration.shots == 40 && calibration.estimate([swing(8)])?.call == .square)
        // Misses to one side only: the other side is taken to be as far away.
        let oneSided = marks(.right, each: 5).filter { $0.startLine != .left }
        #expect(FaceCalibration(oneSided, handedness: .right).estimate([swing(35)])?.call == .closed)
    }

    @Test func familiesAreSeparateAndShortShotsHaveNone() {
        #expect(FaceCalibration.Family(.driver) == .woods && FaceCalibration.Family(.iron) == .irons)
        #expect([Club.chip, .pitch, .putter].allSatisfy { FaceCalibration.Family($0) == nil })
    }

    /// Made-up golfers whose face, grip, start line and timing vary. Shows that the arithmetic keeps its 80% promise when its
    /// assumptions hold; it says nothing about real golfers.
    @Test func callsAreRightAsOftenAsPromised() {
        var random = SeededRandom(7)
        var called = 0, right = 0, unsure = 0, disagreed = 0
        for _ in 0..<300 {
            let grip = 10 * random.gaussian(), spread = 12.0, error = 6.0
            func shot() -> (swing: SwingRecord, line: StartLine) {
                let face = spread * random.gaussian() // positive closed
                let line: StartLine = face > 7 ? .left : face < -7 ? .right : .straight
                return (swing(grip + face + error * random.gaussian()), line)
            }
            let calibration = FaceCalibration((0..<20).map { _ in var s = shot(); s.swing.startLine = s.line; return s.swing }, handedness: .right)
            guard calibration.state == .ready else { disagreed += 1; continue }
            for _ in 0..<20 {
                let s = shot()
                guard let call = calibration.estimate([s.swing])?.call else { unsure += 1; continue }
                called += 1
                if call == (s.line == .left ? .closed : s.line == .right ? .open : .square) { right += 1 }
            }
        }
        print("FACE called \(called), right \(Double(right) / Double(called)), unsure \(unsure), no calibration \(disagreed) of 300")
        #expect(called > 300 && Double(right) / Double(called) > 0.8)
    }

    @Test func proRangeExistsOnlyWhereItIsSourced() throws {
        let hips = try #require(ProRange.typical(.hipTurnAtImpact, stroke: .full))
        #expect([20, 32, 41, 50, 53].map(hips.excess) == [-12, 0, 0, 0, 3])
        for kind in MetricKind.allCases { for stroke in StrokeType.allCases where !(kind == .hipTurnAtImpact && stroke == .full) {
            #expect(ProRange.typical(kind, stroke: stroke) == nil)
        } }
    }
}
