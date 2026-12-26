import SwiftUI
import SwingCore
import SwingSession

/// The measurements a golfer can set a target for.
enum MetricTarget: Hashable {
    case tempo, backswing, hipTurn, headRotation

    init?(_ kind: MetricKind) {
        switch kind {
        case .tempoRatio: self = .tempo
        case .backswingDuration: self = .backswing
        case .hipTurnBackswing: self = .hipTurn
        case .headPeakRotationAtImpact: self = .headRotation
        default: return nil
        }
    }

    /// The band to aim for on a chart. nil when the target is off or has no lower and upper limit.
    func range(_ targets: SwingTargets) -> ClosedRange<Double>? {
        switch self {
        case .tempo: (targets.tempoRatio - targets.tempoTolerance)...(targets.tempoRatio + targets.tempoTolerance)
        case .backswing: targets.backswingDuration...targets.backswingDuration
        case .hipTurn: targets.hipTurnDegrees.map { $0...$0 }
        case .headRotation: targets.maxHeadRotationDegrees.map { $0...$0 }
        }
    }

    @MainActor func set(_ value: Double, club: Club, controller: PracticeController) {
        var targets = controller.settings.targets(for: club)
        switch self {
        case .tempo: targets.tempoRatio = min(5, max(1, (value * 10).rounded() / 10))
        case .backswing: targets.backswingDuration = min(1.6, max(0.3, (value * 20).rounded() / 20))
        case .hipTurn: targets.hipTurnDegrees = min(80, max(10, value.rounded()))
        case .headRotation: targets.maxHeadRotationDegrees = min(45, max(2, value.rounded()))
        }
        controller.settings.targets[club] = targets
    }
}

/// Sliders for one target, used in Settings and on the measurement's own screen.
struct TargetControls: View {
    let club: Club
    let target: MetricTarget
    @Environment(PracticeController.self) private var controller

    var body: some View {
        let targets = Binding(get: { controller.settings.targets(for: club) }, set: { controller.settings.targets[club] = $0 })
        switch target {
        case .tempo:
            ValueSlider(title: "Ratio", value: targets.tempoRatio, range: 1...5, step: 0.1, text: Format.ratio(targets.wrappedValue.tempoRatio))
            ValueSlider(title: "Allowed either side", value: targets.tempoTolerance, range: 0.1...1, step: 0.1, text: String(format: "%.1f", targets.wrappedValue.tempoTolerance))
        case .backswing:
            ValueSlider(title: "Backswing time", value: targets.backswingDuration, range: 0.3...1.6, step: 0.05, text: Format.seconds(targets.wrappedValue.backswingDuration))
        case .hipTurn: optional("Hip turn", targets.hipTurnDegrees, starting: 45, range: 10...80)
        case .headRotation: optional("Most head rotation", targets.maxHeadRotationDegrees, starting: 20, range: 2...45)
        }
    }

    @ViewBuilder private func optional(_ title: String, _ value: Binding<Double?>, starting: Double, range: ClosedRange<Double>) -> some View {
        Toggle(title, isOn: Binding(get: { value.wrappedValue != nil }, set: { value.wrappedValue = $0 ? starting : nil }))
        if let current = value.wrappedValue {
            ValueSlider(title: "\(title) target", value: Binding(get: { current }, set: { value.wrappedValue = $0 }), range: range, step: 1, text: String(format: "%.0f°", current))
        }
    }
}
