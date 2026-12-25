import Foundation
import SwingCore

public struct SwingAnalyzer: SwingAnalyzing {
    public init() {}
    public func makeDetector(source: SensorSource, club: Club, settings: UserSettings) -> any SwingDetecting { StubDetector() }
    public func analyze(_ swing: DetectedSwing, capture: MotionCapture, context: AnalysisContext) -> SwingAnalysis {
        SwingAnalysis(metrics: [], quality: [], confidence: 0)
    }
    public func calibrate(source: SensorSource, samples: [MotionSample]) throws -> SensorCalibration {
        throw SwingError.calibrationFailed("Not implemented")
    }
}

struct StubDetector: SwingDetecting {
    var currentPhase: SwingPhase? { nil }
    mutating func process(_ sample: MotionSample) -> DetectedSwing? { nil }
    mutating func reset() {}
}

public struct CoachingEngine: Coaching {
    public init() {}
    public func insights(for session: SessionRecord, history: [SessionRecord], settings: UserSettings) -> [CoachingInsight] { [] }
}
