import Foundation
import SwingCore

/// Builds what is said after a swing. Unavailable metrics are never read as numbers.
enum SpokenFeedback {
    /// Warnings need at least this metric confidence.
    static let warningConfidence = 0.4

    static func phrase(for swing: SwingRecord, settings: UserSettings) -> String? {
        var sentences: [String] = []
        if settings.audio.speechEnabled, !settings.audio.spokenMetrics.isEmpty {
            let readouts = settings.audio.spokenMetrics.compactMap { swing.metric($0).flatMap(readout) }
            sentences += readouts.isEmpty ? ["Swing recorded, no reading available"] : readouts
        }
        if settings.audio.warningsEnabled { sentences += warnings(for: swing, targets: settings.targets(for: swing.club)) }
        return sentences.isEmpty ? nil : sentences.joined(separator: ". ") + "."
    }

    static func readout(_ metric: Metric) -> String? {
        guard metric.value.isFinite else { return nil }
        if metric.kind == .hipToWristLag {
            return "Hips \(metric.value >= 0 ? "led" : "trailed") the wrist by \(quantity(abs(metric.value), .milliseconds))"
        }
        let about = metric.provenance == .estimated ? "about " : ""
        return "\(name(metric.kind)) \(about)\(quantity(metric.value, metric.kind.unit))"
    }

    /// Compares only against targets the golfer owns.
    static func warnings(for swing: SwingRecord, targets: SwingTargets) -> [String] {
        func value(_ kind: MetricKind) -> Double? {
            guard let m = swing.metric(kind), m.confidence >= warningConfidence, m.value.isFinite else { return nil }
            return m.value
        }
        var result: [String] = []
        if let tempo = value(.tempoRatio), abs(tempo - targets.tempoRatio) > targets.tempoTolerance {
            result.append("Tempo \(tempo > targets.tempoRatio ? "above" : "below") your target of \(quantity(targets.tempoRatio, .ratio))")
        }
        if let target = targets.hipTurnDegrees, let turn = value(.hipTurnBackswing).map(abs), turn < target {
            result.append("Hip turn under your target of \(quantity(target, .degrees))")
        }
        if let limit = targets.maxHeadRotationDegrees, let head = value(.headPeakRotationAtImpact).map(abs), head > limit {
            result.append("Head rotation over your limit of \(quantity(limit, .degrees))")
        }
        return result
    }

    private static func name(_ kind: MetricKind) -> String {
        switch kind {
        case .backswingDuration: "Backswing"
        case .downswingDuration: "Downswing"
        case .hipTurnBackswing: "Hip turn"
        default: kind.displayName.replacingOccurrences(of: ",", with: "")
        }
    }

    static func quantity(_ value: Double, _ unit: MetricUnit) -> String {
        switch unit {
        case .seconds: "\(words(value, decimals: 2)) seconds"
        case .ratio: "\(words(value, decimals: 1)) to one"
        case .degrees: counted(value.rounded(), "degree")
        case .degreesPerSecond: "\(words((value / 10).rounded() * 10, decimals: 0)) degrees per second"
        case .metersPerSecond: "\(words(value, decimals: 1)) meters per second"
        case .g: "\(words(value, decimals: 1)) G"
        case .score: "\(words(value, decimals: 0)) percent"
        case .milliseconds: counted(value.rounded(), "millisecond")
        }
    }

    private static func counted(_ value: Double, _ noun: String) -> String {
        "\(words(value, decimals: 0)) \(noun)\(abs(value) == 1 ? "" : "s")"
    }

    /// Spelled out so every voice reads decimals the same way: 2.9 is "two point nine", 0.80 is "zero point eight".
    static func words(_ value: Double, decimals: Int) -> String {
        guard value.isFinite, abs(value) < 1_000_000 else { return "out of range" }
        let scale = Int(pow(10, Double(decimals)))
        let scaled = Int((abs(value) * Double(scale)).rounded())
        var text = integerWords(scaled / scale)
        var fraction = String(String(scaled % scale + scale).dropFirst())
        while fraction.last == "0" { fraction.removeLast() }
        if decimals > 0, !fraction.isEmpty {
            text += " point " + fraction.compactMap(\.wholeNumberValue).map(integerWords).joined(separator: " ")
        }
        return value < 0 && scaled > 0 ? "minus " + text : text
    }

    private static let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
                                "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    private static func integerWords(_ n: Int) -> String {
        switch n {
        case ..<20: small[n]
        case ..<100: tens[n / 10] + (n % 10 == 0 ? "" : "-" + small[n % 10])
        case ..<1000: small[n / 100] + " hundred" + (n % 100 == 0 ? "" : " " + integerWords(n % 100))
        default: integerWords(n / 1000) + " thousand" + (n % 1000 == 0 ? "" : " " + integerWords(n % 1000))
        }
    }
}
