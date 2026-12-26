import Foundation
import SwingCore

/// Thresholds for one source and stroke. Rates in rad/s, rotations in radians, times in seconds.
///
/// Values are engineering starting points chosen from typical swing ranges and synthetic data.
/// They have not been validated against recorded golf swings.
public struct DetectorConfiguration: Sendable, Hashable {
    /// Hip mode looks only at rotation about the vertical.
    public var usesHipRotation = false
    /// Smallest peak rate that can be a downswing.
    public var minimumPeakRate = 7.0
    /// Smallest backswing rotation about the dominant axis.
    public var minimumBackswingRotation = 1.2
    public var backswingDuration: ClosedRange<TimeInterval> = 0.35...1.9
    public var downswingDuration: ClosedRange<TimeInterval> = 0.1...0.65
    public var tempoRatio: ClosedRange<Double> = 1.2...8
    /// Downswing peak rate over backswing peak rate. Rejects walking, waving and club twirls.
    public var minimumPeakRatio = 1.3
    /// Forward rotation over backswing rotation. Below this the swing stopped short of the ball.
    /// Punches and held-off finishes go only a little past it.
    public var minimumForwardRotationRatio = 1.3
    /// Opposition of back and down rotation axes, 1 = exactly reversed.
    public var minimumAxisOpposition = 0.6
    /// Net rotation about one axis over total rotation, in the downswing. In hip mode the axis is the
    /// vertical and the backswing must pass too.
    public var minimumPlanarity = 0.55
    /// Arm angle at peak rate relative to address, in units of the backswing rotation.
    public var peakAngleFraction: ClosedRange<Double> = -0.45...0.45
    /// Sign of a downswing about the vertical: +1 right-handed, -1 left-handed. nil = unknown.
    public var expectedVerticalTurn: Double?
    /// Longest mean pre-takeaway rate, as a fraction of the backswing peak. nil = affects confidence only.
    public var maximumAddressRateFraction: Double?
    /// RMS user acceleration limit before takeaway in g; applied with `maximumAddressRateFraction`.
    public var maximumAddressAcceleration = 0.12
    /// Motion after the finish must stay under this fraction of the peak, otherwise it is repetitive movement.
    public var maximumSettleFraction = 0.6
    public var settleDuration: TimeInterval = 0.3
    /// Largest gyro offset learned while still. Anything above it is taken for real motion.
    public var maximumBias = 0.08
    /// Rate considered motionless.
    public var stillRate = 0.35
    /// Lowest onset threshold; sits above gyro noise and tremor.
    public var onsetFloor = 0.12
    /// Low-pass corner for boundary refinement, Hz.
    public var cutoff = 14.0
    /// Data gaps longer than this abort a swing.
    public var maximumGap: TimeInterval = 0.2
    /// Look-back length. Together with `minimumSampleInterval` this bounds memory.
    public var bufferDuration: TimeInterval = 8
    /// Faster streams are decimated to this spacing.
    public var minimumSampleInterval: TimeInterval = 0.0039
    public var maximumFollowThrough: TimeInterval = 1.6
    /// Confidence of a textbook swing from this source.
    public var baseConfidence = 0.95
    /// False when this source cannot see the stroke.
    public var isEnabled = true

    public init() {}

    /// Defaults for a source and stroke. `sensitivity` 0 (strict) ... 1 (sensitive) scales the rate and
    /// rotation minimums by 1.5 ... 0.67; 0.5 leaves them unchanged.
    public init(source: SensorSource, stroke: StrokeType, sensitivity: Double) {
        if source == .phone { self.init(hipStroke: stroke) } else { self.init(wristStroke: stroke) }
        // Headphones never detect: head motion alone cannot identify a swing.
        if source == .headphones { isEnabled = false }
        let clamped = sensitivity.isFinite ? min(1, max(0, sensitivity)) : 0.5
        let scale = pow(1.5, (0.5 - clamped) * 2)
        minimumPeakRate *= scale
        minimumBackswingRotation *= scale
    }

    /// Applies the golfer's adjustments, each kept inside a range where the detector still works. Strokes that
    /// this source cannot see stay off.
    public mutating func apply(_ tuning: DetectorTuning) {
        func safe(_ value: Double?, _ range: ClosedRange<Double>) -> Double? {
            value.flatMap { $0.isFinite ? min(range.upperBound, max(range.lowerBound, $0)) : nil }
        }
        if let scale = safe(tuning.peakRateScale, 0.5...2) {
            minimumPeakRate *= scale
            minimumBackswingRotation *= scale
        }
        if let ratio = safe(tuning.minimumPeakRatio, 1.05...2.5) { minimumPeakRatio = ratio }
        if let share = safe(tuning.minimumPlanarity, 0.3...0.95) { minimumPlanarity = share }
        if let fraction = safe(tuning.maximumSettleFraction, 0.2...1) { maximumSettleFraction = fraction }
        if let fraction = safe(tuning.maximumAddressRateFraction, 0.1...1.5) {
            // Full swings have no address limits of their own; this adds one for rotation only.
            if maximumAddressRateFraction == nil { maximumAddressAcceleration = .infinity }
            maximumAddressRateFraction = fraction
        }
    }

    private init(wristStroke: StrokeType) {
        switch wristStroke {
        case .full: break
        case .pitch:
            minimumPeakRate = 4
            minimumBackswingRotation = 0.6
            minimumAxisOpposition = 0.8
            // Pitches are no faster than a brisk arm swing, so ask for a fairly quiet start and end.
            maximumAddressRateFraction = 0.6
            maximumAddressAcceleration = 0.15
            maximumSettleFraction = 0.45
        case .chip:
            minimumPeakRate = 1.8
            minimumBackswingRotation = 0.25
            backswingDuration = 0.25...1.6
            tempoRatio = 1.05...6
            minimumPeakRatio = 1.2
            minimumAxisOpposition = 0.8
            minimumPlanarity = 0.7
            maximumAddressRateFraction = 0.45
            maximumSettleFraction = 0.5
            stillRate = 0.25
            onsetFloor = 0.07
            cutoff = 10
        case .putt:
            minimumPeakRate = 0.45
            minimumBackswingRotation = 0.06
            backswingDuration = 0.25...1.6
            downswingDuration = 0.12...0.9
            tempoRatio = 1.05...5
            minimumPeakRatio = 1.15
            minimumAxisOpposition = 0.9
            minimumPlanarity = 0.8
            maximumAddressRateFraction = 0.3
            maximumAddressAcceleration = 0.06
            maximumSettleFraction = 0.45
            stillRate = 0.12
            onsetFloor = 0.035
            cutoff = 6
        }
    }

    private init(hipStroke: StrokeType) {
        usesHipRotation = true
        minimumForwardRotationRatio = 1.5
        baseConfidence = 0.6
        minimumPeakRatio = 1.2
        minimumPlanarity = 0.55
        maximumAddressRateFraction = 0.45
        maximumAddressAcceleration = 0.12
        maximumSettleFraction = 0.65
        backswingDuration = 0.35...1.6
        downswingDuration = 0.12...0.6
        tempoRatio = 1.3...8
        peakAngleFraction = -0.7...1
        stillRate = 0.25
        onsetFloor = 0.07
        cutoff = 8
        switch hipStroke {
        case .full:
            minimumPeakRate = 2.6
            minimumBackswingRotation = 0.3
        case .pitch:
            minimumPeakRate = 1.7
            minimumBackswingRotation = 0.17
        case .chip, .putt:
            isEnabled = false // see StrokeType.needsWristSensor
        }
    }
}
