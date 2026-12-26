import Foundation
import SwingCore
import SwingSimulation
import Testing
@testable import SwingAnalytics

/// Cross-checks against the independently written range simulator.
@Suite struct SimulatorTests {
    /// Largest accepted error, in each metric's unit.
    static let limits: [MetricKind: Double] = [
        .peakWristAngularVelocity: 5, .peakWristSpeed: 0.3, .peakWristAcceleration: 1.5, .swingPlaneAngle: 3,
        .wristRotationBackswing: 6, .wristRotationDownswing: 6, .headYawRange: 1, .headPitchRange: 1, .headRollRange: 1,
        .headPeakAngularVelocity: 4, .hipTurnBackswing: 1.5, .hipTurnDownswing: 3, .hipPeakAngularVelocity: 6,
        .hipToWristLag: 15, .hipTurnAtImpact: 3, .wristRotationAtImpact: 6,
    ]

    @Test(arguments: [Club.driver, .iron, .pitch, .chip, .putter], Handedness.allCases)
    func rangeSession(club: Club, hand: Handedness) throws {
        let rig = SensorRig(hand: hand, seed: UInt64(club.displayName.count))
        let recording = SimulatedSession.range(club: club, swings: 5, rig: rig).generate()
        let analyzer = SwingAnalyzer(), preferences = settings(hand)
        let context = AnalysisContext(club: club, settings: preferences,
                                      clockOffsets: [.watch: ClockOffset(offset: 0, uncertainty: 0.004)])
        for source in [SensorSource.watch, .phone] where source == .watch || club.stroke == .full {
            var detector = analyzer.makeDetector(source: source, club: club, settings: preferences)
            let found = recording.capture[source].compactMap { detector.process($0) }
            #expect(found.count == recording.swings.count, "\(source) \(club) \(hand)")
            var worst: [MetricKind: Double] = [:], tempoError = 0.0
            for truth in recording.swings {
                guard let swing = found.first(where: { abs($0.timeline.impact - truth.timeline.impact) < 0.2 }) else {
                    Issue.record("\(source) missed \(club)"); continue
                }
                let clip = recording.capture.clipped(to: (swing.timeline.address - 1)...(swing.timeline.finish + 0.5))
                let result = analyzer.analyze(swing, capture: clip, context: context)
                var expectations = truth.expected
                // Hip turn is measured from the deepest point; from address it is the difference. The model returns the forearm to address.
                expectations[.hipTurnAtImpact] = expectations[.hipTurnDownswing]! - expectations[.hipTurnBackswing]!
                expectations[.wristRotationAtImpact] = 0
                for (kind, expected) in expectations {
                    guard let m = result.metrics.first(where: { $0.kind == kind }) else { continue }
                    if abs(m.value - expected) > abs(worst[kind] ?? 0) { worst[kind] = m.value - expected }
                }
                tempoError = max(tempoError, abs(swing.timeline.tempoRatio! / truth.timeline.tempoRatio! - 1))
            }
            #expect(tempoError < (source == .watch ? 0.05 : 0.2))
            for (kind, limit) in Self.limits where source == .watch {
                // A putt barely defines a plane, and roll is measured against it.
                if club == .putter, kind == .swingPlaneAngle { continue }
                #expect(abs(worst[kind] ?? 0) <= limit, "\(kind) \(club) \(hand): \(worst[kind] ?? 0)")
            }
        }
    }

    /// Dropouts and clock error must cost confidence, never crash or invent metrics.
    @Test func degradedCapture() throws {
        let scenario = SwingScenario(club: .iron).generate()
        let analyzer = SwingAnalyzer(), preferences = settings()
        var detector = analyzer.makeDetector(source: .watch, club: .iron, settings: preferences)
        let swing = try #require(scenario.capture[.watch].compactMap { detector.process($0) }.first)
        let context = AnalysisContext(club: .iron, settings: preferences)
        let clean = analyzer.analyze(swing, capture: scenario.capture, context: context)
        var thin = scenario.capture
        for (source, samples) in thin.streams {
            thin.streams[source] = samples.enumerated().filter { $0.offset % 10 > 3 }.map(\.element)
        }
        let poor = analyzer.analyze(swing, capture: thin, context: context)
        #expect(poor.confidence < clean.confidence)
        for metric in poor.metrics {
            let before = try #require(clean.metrics.first { $0.kind == metric.kind })
            #expect(metric.confidence < before.confidence + 1e-9, "\(metric.kind)")
        }
    }
}
