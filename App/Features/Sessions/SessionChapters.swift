import Charts
import SwiftUI
import SwingCore

/// The measurements of a session with one club, sensor by sensor. One choice of swing drives every chapter.
struct SessionChapters: View {
    let swings: [SwingRecord]
    let club: Club
    let sources: [SensorSource]
    let settings: UserSettings
    @State private var picked: UUID?

    private var counted: [SwingRecord] { swings.filter { !$0.isPracticeSwing } }
    private var target: SwingTargets { settings.targets(for: club) }
    private var isShort: Bool { club.stroke == .putt || club.stroke == .chip }
    /// The chosen swing, or nil for the average.
    private var swing: SwingRecord? { counted.first { $0.id == picked } }

    private func value(_ kind: MetricKind) -> Double? {
        if let swing { return swing.value(kind) }
        return swings.statistics(kind)?.mean
    }
    private func has(_ kinds: MetricKind...) -> Bool { counted.contains { swing in kinds.contains { swing.metric($0) != nil } } }

    private func cell(_ label: String, _ kind: MetricKind, qualifier: ((Double) -> String)? = nil, magnitude: Bool = false) -> StatCell? {
        // Left out when no swing here has it, so a missing number always means this swing.
        guard has(kind) else { return nil }
        let value = value(kind)
        var note: String?
        if swing == nil, let s = swings.statistics(kind), s.count > 1 { note = "\(kind.formatted(s.minimum)) to \(kind.formatted(s.maximum))" }
        return StatCell(label: label, value: value.map { kind.formatted(magnitude ? abs($0) : $0) }, qualifier: value.flatMap { qualifier?($0) }, note: note)
    }

    var body: some View {
        if counted.isEmpty {
            EmptyNote(title: "Only practice swings", message: "Count a swing to see its measurements here.", symbol: "minus.circle")
        } else {
            tempo
            path
            hips
            head
        }
    }

    private var stepper: some View { SwingStepper(swings: counted, selection: $picked) }

    // MARK: Tempo

    private var tempo: some View {
        Chapter(number: 1, title: "Tempo", explanation: "Tempo is backswing time divided by downswing time. Both come from your wrist sensor when you wear one, and otherwise from the phone, which is less exact. Impact is estimated from the motion, not from the ball.") {
            stepper
            if has(.tempoRatio) {
                StatStrip(cells: [tempoCell, cell("Back", .backswingDuration), cell("Down", .downswingDuration)].compactMap { $0 })
                if let back = value(.backswingDuration), let down = value(.downswingDuration) { TempoTimeline(backswing: back, downswing: down) }
                BySwingChart(title: "Tempo by swing", unit: "Ratio to 1", kind: .tempoRatio, swings: counted,
                             guide: (target.tempoRatio, "Your target"), selection: $picked)
                Text(consistency).font(.subheadline).foregroundStyle(Palette.inkSecondary)
            } else {
                Text("No tempo was measured with this club.").foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    private var tempoCell: StatCell? {
        var result = cell("Tempo", .tempoRatio)
        result?.isGood = value(.tempoRatio).map(target.contains(tempo:)) ?? false
        return result
    }

    private var consistency: String {
        let tempos = counted.compactMap { $0.value(.tempoRatio) }
        let hits = "\(tempos.count(where: target.contains(tempo:))) of \(Format.swings(tempos.count)) landed in your target range."
        guard let steady = MetricStatistics(tempos)?.consistency else { return hits }
        return hits + " Consistency was \(Format.percent(steady)), where 100% means identical swings."
    }

    // MARK: Hand path

    private var path: some View {
        Chapter(number: 2, title: "Hand path", explanation: "The shape your hands draw, seen from the front and worked out from the sensor on your wrist. It is an estimate of your hands, not the path of the clubhead, and it is enlarged to fit.") {
            let traces = counted.compactMap { swing in swing.path.map { (swing.id, HandTrace($0, handedness: settings.handedness)) } }
            if !traces.isEmpty || has(.swingPlaneAngle, .peakWristAngularVelocity, .strokeBalance) {
                stepper
                StatStrip(cells: (isShort
                    ? [cell("Through to back", .strokeBalance), cell("Peak rotation", .peakWristAngularVelocity)]
                    : [cell("Hand plane", .swingPlaneAngle), cell("Off plane", .planeDeviation), cell("Peak rotation", .peakWristAngularVelocity)]).compactMap { $0 })
                if let swing {
                    if let trace = traces.first(where: { $0.0 == swing.id })?.1 { drawing([trace]) } else {
                        Text("There is no path for this swing.").foregroundStyle(Palette.inkSecondary)
                    }
                } else if !traces.isEmpty { drawing(traces.map(\.1)) }
            } else {
                SensorNeeded(title: "Needs Apple Watch", message: "Wear your watch or an arm sensor next time to see the path of your hands.")
            }
        }
    }

    private func drawing(_ traces: [HandTrace]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HandPathsView(traces: traces).frame(height: 200).background(Palette.inset, in: .rect(cornerRadius: 12))
            TempoLegend(downswing: "Down to est. impact").font(.caption)
        }
    }

    // MARK: Hips

    private func turn(_ swing: SwingRecord) -> HipTurnView.Turn? {
        swing.value(.hipTurnBackswing).map { .init(top: $0, impact: swing.value(.hipTurnAtImpact)) }
    }

    private var hips: some View {
        Chapter(number: 3, title: "Hips", explanation: "How far your hips turn from address, estimated from the phone in your pocket or on your belt. A phone in a pocket partly follows your leg, so compare your own swings instead of aiming for an exact number. Sideways movement is not shown, because a phone cannot measure it as a distance.") {
            if has(.hipTurnBackswing) {
                stepper
                StatStrip(cells: [cell("Top", .hipTurnBackswing) { _ in "away" },
                                  cell("Impact", .hipTurnAtImpact, qualifier: { $0 >= 0 ? "open" : "closed" }, magnitude: true),
                                  cell("Lead wrist by", .hipToWristLag)].compactMap { $0 })
                if let top = value(.hipTurnBackswing) {
                    HipTurnView(turn: .init(top: top, impact: value(.hipTurnAtImpact)), others: swing == nil ? counted.compactMap(turn) : [],
                                backswing: value(.backswingDuration) ?? 0.8, downswing: value(.downswingDuration) ?? 0.27, handedness: settings.handedness)
                } else {
                    Text("Hip turn was not measured for this swing.").foregroundStyle(Palette.inkSecondary)
                }
            } else if isShort, sources.contains(.phone) {
                Text("Hips barely turn in this stroke, so there is nothing to measure.").foregroundStyle(Palette.inkSecondary)
            } else {
                SensorNeeded(title: "Needs your iPhone on you", message: "Keep your phone in a front pocket or on your belt to see your hips turn.")
            }
        }
    }

    // MARK: Head

    private var head: some View {
        Chapter(number: 4, title: "Head", explanation: "How far your head has turned from address, measured by headphones with motion sensors. This is rotation only. It cannot show whether your head moved sideways or up and down.") {
            if has(.headPeakRotationAtImpact, .headStability) {
                stepper
                StatStrip(cells: [cell("At impact", .headPeakRotationAtImpact), cell("Nod", .headPitchRange), cell("Stability", .headStability)].compactMap { $0 })
                if has(.headPeakRotationAtImpact) {
                    BySwingChart(title: "Head turn by swing", unit: "Degrees at est. impact", kind: .headPeakRotationAtImpact, swings: counted,
                                 guide: target.maxHeadRotationDegrees.map { ($0, "Your limit") }, selection: $picked)
                }
            } else {
                SensorNeeded(title: "Needs headphones", message: "Wear AirPods or Beats with motion sensors to see how quiet your head stays.")
            }
        }
    }
}

/// Backswing and downswing to scale on a time axis.
private struct TempoTimeline: View {
    let backswing: Double
    let downswing: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                BarMark(xStart: .value("Start", 0), xEnd: .value("Top", backswing), y: .value("Swing", ""), height: 14).foregroundStyle(Palette.backswing)
                BarMark(xStart: .value("Top", backswing), xEnd: .value("Impact", backswing + downswing), y: .value("Swing", ""), height: 14).foregroundStyle(Palette.downswing)
            }
            .chartXScale(domain: 0...max(1.2, backswing + downswing + 0.1))
            .chartYAxis(.hidden)
            .chartXAxis { AxisMarks(values: .stride(by: 0.5)) { value in
                AxisTick().foregroundStyle(Palette.neutralMark)
                if let x = value.as(Double.self) { AxisValueLabel(String(format: "%.1f s", x), anchor: x == 0 ? .topLeading : .top).font(.label) }
            } }
            .frame(height: 46)
            .accessibilityHidden(true)
            TempoLegend(backswing: "Back", downswing: "Down to est. impact")
        }
    }
}
