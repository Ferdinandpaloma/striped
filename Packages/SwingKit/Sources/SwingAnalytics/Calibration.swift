import Foundation
import simd
import SwingCore

/// Limits for an address-position calibration. Rates in rad/s.
public struct CalibrationConfiguration: Sendable {
    public var minimumDuration: TimeInterval = 1
    public var minimumSamples = 20
    /// Quietest stretch of this length is used, so settling at the start is forgiven.
    public var window: TimeInterval = 1.2
    public var maximumRate = 0.15
    /// Head and hips sway more than a gripped hand.
    public var maximumBodyRate = 0.22
    public var maximumTiltSpread = 4.0 // degrees
    public init() {}
}

extension SwingAnalyzer {
    public func calibrate(source: SensorSource, samples: [MotionSample]) throws -> SensorCalibration {
        let c = CalibrationConfiguration()
        let clean = Signal.cleaned(samples)
        guard let first = clean.first, let last = clean.last else {
            throw SwingError.calibrationFailed("No motion data arrived from \(source.displayName). Check that it is connected and try again.")
        }
        guard last.timestamp - first.timestamp >= c.minimumDuration, clean.count >= c.minimumSamples else {
            throw SwingError.calibrationFailed("Not enough motion data from \(source.displayName). Hold your address position for two seconds.")
        }

        // Quietest window, by sliding sums.
        var best = clean[...], bestRate = Double.infinity
        var low = 0, energy = 0.0
        for high in clean.indices {
            energy += simd_length_squared(clean[high].rotationRate)
            while clean[high].timestamp - clean[low].timestamp > c.window {
                energy -= simd_length_squared(clean[low].rotationRate)
                low += 1
            }
            let span = clean[high].timestamp - clean[low].timestamp
            guard span >= min(c.window, last.timestamp - first.timestamp) * 0.9 else { continue }
            let rms = (max(0, energy) / Double(high - low + 1)).squareRoot()
            if rms < bestRate { bestRate = rms; best = clean[low...high] }
        }

        let isBody = source == .phone || source == .headphones
        let limit = isBody ? c.maximumBodyRate : c.maximumRate
        guard bestRate <= limit else {
            throw SwingError.calibrationFailed("Hold still in your address position. \(source.displayName) was moving during calibration.")
        }
        let count = Double(best.count)
        let gravity = best.reduce(Vector3.zero) { $0 + $1.gravity } / count
        guard (0.8...1.2).contains(simd_length(gravity)) else {
            throw SwingError.calibrationFailed("\(source.displayName) has not found which way is up yet. Wait a moment and try again.")
        }
        guard let mean = Signal.meanAttitude(best.map(\.attitude)) else {
            throw SwingError.calibrationFailed("\(source.displayName) did not report its orientation. Try again.")
        }

        // Trust measured gravity over attitude for tilt, keeping the attitude's heading.
        let down = mean.act(simd_normalize(gravity))
        let error = acos(min(1, max(-1, -down.z))).degrees
        guard error < 15 else {
            throw SwingError.calibrationFailed("\(source.displayName) orientation is still settling. Hold still for a few seconds and try again.")
        }
        let correction = Quaternion(simd_quatd(from: down, to: Vector3(0, 0, -1)))
        let address = (correction * mean).normalized

        let unit = simd_normalize(gravity)
        let tiltSpread = best.map { acos(min(1, max(-1, simd_dot(simd_normalizeSafe($0.gravity), unit)))).degrees }.max() ?? 0
        guard tiltSpread <= c.maximumTiltSpread else {
            throw SwingError.calibrationFailed("Hold still in your address position. \(source.displayName) tilted during calibration.")
        }
        let bias = best.reduce(Vector3.zero) { $0 + $1.rotationRate } / count
        let gaps = Signal.gaps(in: Array(best), threshold: 0.1).reduce(0) { $0 + $1.duration }
        let quality = (1 - 0.6 * Signal.ramp(bestRate, 0.02, limit))
            * (1 - 0.2 * Signal.ramp(error, 1, 10))
            * (1 - 0.2 * Signal.ramp(tiltSpread, 0.5, c.maximumTiltSpread))
            * (1 - 0.5 * Signal.ramp(gaps, 0, 0.5))
        return SensorCalibration(source: source, date: Date(), addressAttitude: address,
                                 deviceToBody: Signal.deviceToBody(addressAttitude: address),
                                 gyroBias: bias, stillness: bestRate, quality: quality)
    }
}
