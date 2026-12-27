import Foundation

/// What is typical among tour players: the mean, and one standard deviation either side. Common, not proven better.
/// Every value comes from `swing-targets.md`, which gives its source and limits. Where that file has no usable number there
/// is no range here, and the app says "No pro data".
public struct ProRange: Sendable, Hashable {
    public let low: Double
    public let middle: Double
    public let high: Double

    public static func typical(_ kind: MetricKind, stroke: StrokeType) -> ProRange? {
        switch (kind, stroke) {
        // Cheetham 2014, table 8: 94 tour players with a driver, 41° ± 9° open.
        case (.hipTurnAtImpact, .full): ProRange(low: 32, middle: 41, high: 50)
        default: nil
        }
    }

    /// How far a value is outside: negative below the range, positive above it, 0 inside.
    public func excess(_ value: Double) -> Double { value < low ? value - low : max(0, value - high) }
}
