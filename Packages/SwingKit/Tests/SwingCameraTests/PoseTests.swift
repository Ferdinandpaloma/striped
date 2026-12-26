import Foundation
import simd
import Testing
@testable import SwingCamera

private func frame(_ time: Double = 0, aspect: Double = 1, _ joints: [PoseJoint: (Double, Double)], confidence: Double = 0.9) -> PoseFrame {
    PoseFrame(timestamp: time, aspectRatio: aspect,
              joints: joints.mapValues { PosePoint(x: $0.0, y: $0.1, confidence: confidence) })
}

/// Golfer facing the camera: the golfer's left side is on the image right.
private func body(halfShoulder: Double = 0.1, confidence: Double = 0.9, time: Double = 0) -> PoseFrame {
    frame(time, [.leftShoulder: (0.5 + halfShoulder, 0.7), .rightShoulder: (0.5 - halfShoulder, 0.7),
                 .leftHip: (0.56, 0.4), .rightHip: (0.44, 0.4),
                 .leftElbow: (0.5 + halfShoulder, 0.55), .leftWrist: (0.5 + halfShoulder, 0.4)], confidence: confidence)
}

@Suite struct GeometryTests {
    @Test func elbowAngles() throws {
        #expect(abs(try #require(PoseGeometry.angle([0, 1], vertex: [0, 0], [0, -1])) - 180) < 1e-9)
        #expect(abs(try #require(PoseGeometry.angle([0, 1], vertex: [0, 0], [1, 0])) - 90) < 1e-9)
        #expect(PoseGeometry.angle([0, 0], vertex: [0, 0], [1, 0]) == nil)
        let m = PoseGeometry.metrics(for: body())
        #expect(abs(try #require(m.leftElbowAngle) - 180) < 1e-6)
        #expect(m.rightElbowAngle == nil)
    }

    @Test func aspectRatioIsCorrected() throws {
        // In a 2:1 image, equal normalized steps are not equal distances.
        let f = frame(aspect: 2, [.leftShoulder: (0.5, 0.7), .leftElbow: (0.5, 0.5), .leftWrist: (0.6, 0.3)])
        #expect(abs(try #require(PoseGeometry.metrics(for: f).leftElbowAngle) - 135) < 1e-6)
    }

    @Test func tiltSignFollowsGolferNotImage() {
        #expect(abs(PoseGeometry.tilt(left: [1, 1], right: [0, 0]) - 45) < 1e-9)
        #expect(abs(PoseGeometry.tilt(left: [0, 1], right: [1, 0]) - 45) < 1e-9)
        #expect(PoseGeometry.tilt(left: [1, 0], right: [0, 1]) < 0)
    }

    @Test func leanAndNormalizedWrists() throws {
        var f = body()
        #expect(abs(try #require(PoseGeometry.metrics(for: f).torsoLean)) < 1e-9)
        for joint in [PoseJoint.leftShoulder, .rightShoulder] { f.joints[joint]?.x += 0.3 }
        #expect(abs(try #require(PoseGeometry.metrics(for: f).torsoLean) - 45) < 1e-6)
        let wrist = try #require(PoseGeometry.metrics(for: body()).leftWrist)
        #expect(simd_distance(wrist, [0.1 / 0.3, 0]) < 1e-9)
    }

    @Test func turnFromForeshortening() throws {
        #expect(abs(try #require(PoseGeometry.turn(width: 0.5, reference: 1)) - 60) < 1e-9)
        #expect(PoseGeometry.turn(width: 1.2, reference: 1) == 0)
        #expect(PoseGeometry.turn(width: 1, reference: 0) == nil)
    }

    @Test func lowConfidenceIsAbsentNotZero() {
        let m = PoseGeometry.metrics(for: body(confidence: 0.1))
        #expect(m == PoseMetrics(timestamp: 0))
    }

    @Test func lineTowardsCameraHasNoTilt() {
        let m = PoseGeometry.metrics(for: body(halfShoulder: 0.01))
        #expect(m.shoulderTilt == nil)
        #expect(m.hipTilt != nil)
    }

    @Test func takeMeasuresTurnAgainstAddress() throws {
        let frames = (0..<30).map { body(time: 100 + Double($0) / 30) } + [body(halfShoulder: 0.05, time: 101.2)]
        let take = PoseTake(frames: frames)
        #expect(try #require(take.metrics[0].shoulderTurn) < 1e-6)
        #expect(abs(try #require(take.metrics.last?.shoulderTurn) - 60) < 1e-6)
        #expect(take.index(at: 0.1) == 3)
        #expect(abs(take.duration - 1.2) < 1e-9)
    }

    @Test func takeWithoutSquareAddressHasNoTurn() {
        let take = PoseTake(frames: (0..<30).map { body(halfShoulder: 0.03, time: Double($0) / 30) })
        #expect(take.metrics.allSatisfy { $0.shoulderTurn == nil })
        #expect(PoseTake(frames: []).index(at: 0) == nil)
    }

    @Test func viewMappingFitsAndFlips() throws {
        let f = frame(aspect: 0.5, [.nose: (0, 1), .neck: (1, 0)])
        let top = try #require(f.viewPoint(.nose, in: (100, 100), minimumConfidence: 0.3))
        let bottom = try #require(f.viewPoint(.neck, in: (100, 100), minimumConfidence: 0.3))
        #expect(top == (25, 0))
        #expect(bottom == (75, 100))
    }
}

@Suite struct OverlayTests {
    @Test func rotationMovesCornersClockwise() {
        // Top left of a portrait image.
        let f = frame(aspect: 0.5, [.nose: (0, 1), .neck: (0.25, 0.5)])
        let right = f.rotated(clockwise: 90)
        #expect(right.joints[.nose]?.x == 1 && right.joints[.nose]?.y == 1 && right.aspectRatio == 2)
        #expect(f.rotated(clockwise: 180).joints[.nose]?.x == 1 && f.rotated(clockwise: 180).joints[.nose]?.y == 0)
        #expect(f.rotated(clockwise: -90) == f.rotated(clockwise: 270))
        #expect(right.rotated(clockwise: -90) == f && f.rotated(clockwise: 360) == f)
    }

    @Test func mirroringIsForDrawingOnly() {
        let m = body().mirrored()
        #expect(abs((m.joints[.leftShoulder]?.x ?? 0) - 0.4) < 1e-9 && m.joints[.leftShoulder]?.y == 0.7)
    }
}

@Suite struct TakeSummaryTests {
    @Test func startValueAndHighestHands() throws {
        var frames = (0..<60).map { body(time: 50 + Double($0) / 30) }
        frames[2].joints[.leftWrist]?.y = 0.2 // one bad frame at address
        frames[45].joints[.leftWrist]?.y = 0.85
        frames[50].joints[.leftWrist] = nil
        let take = PoseTake(frames: frames)
        #expect(abs(try #require(take.startValue(\.handHeight))) < 1e-9)
        #expect(abs(try #require(take.highestHandsTime) - 1.5) < 1e-9)
        #expect(abs(try #require(take.metrics[45].handHeight) - 1.5) < 1e-9)
        #expect(take.metrics[50].handHeight == nil && take.startValue(\.rightElbowAngle) == nil)
        #expect(PoseTake(frames: []).highestHandsTime == nil)
    }
}

@Suite struct SmoothingTests {
    @Test func reducesJitterAtRest() {
        var filter = OneEuroFilter()
        let output = (0..<200).map { filter.filter(0.5 + ($0.isMultiple(of: 2) ? 0.002 : -0.002), at: Double($0) / 60) }
        #expect(output.suffix(50).allSatisfy { abs($0 - 0.5) < 0.001 })
    }

    @Test func followsFastMotion() {
        var filter = OneEuroFilter()
        var error = 0.0
        for i in 0..<60 { // 3 image heights per second
            let x = Double(i) / 20
            error = abs(filter.filter(x, at: Double(i) / 60) - x)
        }
        #expect(error < 0.05)
    }

    @Test func ignoresRepeatedTimestamps() {
        var filter = OneEuroFilter()
        _ = filter.filter(1, at: 1)
        #expect(filter.filter(9, at: 1) == 1)
    }

    @Test func gatesJointsAndRestartsAfterGap() {
        var smoother = PoseSmoother()
        _ = smoother.smooth(frame(0, [.nose: (0, 0)]))
        #expect(smoother.smooth(frame(0.02, [.nose: (0, 0)], confidence: 0.1)).joints.isEmpty)
        let near = smoother.smooth(frame(0.04, [.nose: (0.001, 0)]))
        #expect((near.joints[.nose]?.x ?? 1) < 0.001)
        #expect(smoother.smooth(frame(1, [.nose: (1, 1)])).joints[.nose]?.x == 1)
    }

    @Test func largestPersonWins() {
        let near = frame(0, [.nose: (0.5, 0.9), .leftAnkle: (0.5, 0.1)]), far = frame(0, [.nose: (0.2, 0.6), .leftAnkle: (0.2, 0.4)])
        #expect(PoseDetector.extent(near) > PoseDetector.extent(far))
    }
}
