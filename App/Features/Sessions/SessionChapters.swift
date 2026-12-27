import SwiftUI
import SwingCore

/// The measurements of a session with one club, sensor by sensor. One choice of swing drives every chapter.
struct SessionChapters: View {
    let swings: [SwingRecord]
    let club: Club
    let sources: [SensorSource]
    let settings: UserSettings
    @State private var picked: UUID?
    @AppStorage(ProGraphic.path.key) private var showsProPath = false
    @AppStorage(ProGraphic.head.key) private var showsProHead = false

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

    private func cell(_ label: String, _ kind: MetricKind, qualifier: ((Double) -> String)? = nil) -> StatCell {
        guard let value = value(kind) else { return StatCell(label: label, note: has(kind) ? nil : "not measured") }
        let shown = kind.split(qualifier == nil ? value : abs(value))
        var note: String?
        if swing == nil, let s = swings.statistics(kind), s.count > 1 { note = kind.range(s.minimum, s.maximum) }
        return StatCell(label: label, value: shown.number, unit: shown.unit, qualifier: qualifier?(value), note: note)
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
        Chapter(number: 1, title: "Tempo", explanation: "Tempo is backswing time divided by downswing time. Both come from your wrist sensor when you wear one, and otherwise from the phone, which is less exact. Impact is estimated from the motion, not from the ball. The dashed line is your target.\n\n" + consistency) {
            stepper
            if has(.tempoRatio) {
                StatStrip(cells: [tempoCell, cell("Back", .backswingDuration), cell("Down", .downswingDuration)])
                if let back = value(.backswingDuration), let down = value(.downswingDuration) { TempoTimeline(backswing: back, downswing: down) }
                BySwingChart(title: "Tempo by swing", unit: "Ratio to 1", kind: .tempoRatio, swings: counted,
                             guide: (target.tempoRatio, "Your target"), selection: $picked)
            } else {
                Text("No tempo was measured with this club.").foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    private var tempoCell: StatCell {
        var result = cell("Tempo", .tempoRatio)
        result.isGood = value(.tempoRatio).map(target.contains(tempo:)) ?? false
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
        Chapter(number: 2, title: "Path, plane & speed", explanation: "The shape your hands draw, seen from the front and worked out from the sensor on your wrist. It is an estimate of your hands, not the path of the clubhead, and it is enlarged to fit.\n\nThe club face is a guess from how far your forearm is rolled at impact compared with address. Your watch cannot see the club. Marked shots teach it your usual grip, wrist angle and shaft lean. It cannot see changes in those from shot to shot, your swing path, or off-center hits, and how your body turns is mixed in. It names a result only when that is at least 80% likely.") {
            let traces = counted.compactMap { swing in swing.path.map { (swing.id, HandTrace($0, handedness: settings.handedness)) } }
            if !traces.isEmpty || has(.swingPlaneAngle, .peakWristAngularVelocity, .strokeBalance, .peakWristSpeed) {
                stepper
                StatStrip(cells: isShort
                    ? [cell("Through to back", .strokeBalance), cell("Peak rotation", .peakWristAngularVelocity)]
                    : [cell("Plane", .swingPlaneAngle), cell("Off plane", .planeDeviation), cell("Hand speed", .peakWristSpeed)])
                if let swing {
                    if let trace = traces.first(where: { $0.0 == swing.id })?.1 { drawing([trace]) } else {
                        Text("There is no path for this swing.").foregroundStyle(Palette.inkSecondary)
                    }
                } else if !traces.isEmpty { drawing(traces.map(\.1)) }
                if club.stroke == .full, has(.swingPlaneAngle, .peakWristAngularVelocity, .wristRotationAtImpact) {
                    Divider().overlay(Palette.line)
                    ClubFaceSection(swings: counted, picked: swing, club: club, settings: settings)
                }
            } else {
                SensorNeeded(title: "Needs Apple Watch", message: "Hand path, plane and speed are measured by your Apple Watch. Wear it for your next session.")
            }
        }
    }

    private func drawing(_ traces: [HandTrace]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Spacer(); ProToggle(.path) }.padding(.bottom, -8)
            HandPathsView(traces: traces).frame(height: 220)
            TempoLegend(downswing: "Down to est. impact").font(.caption)
            if showsProPath { noPro }
        }
    }

    /// No usable numbers were found for the hand path or the head; `swing-targets.md` says why.
    private var noPro: some View {
        ProNotes(lines: ["Address", "Top", "Impact", "Finish"].map { .init(position: $0, text: ProNotes.noData) })
    }

    // MARK: Hips

    private func turn(_ swing: SwingRecord) -> HipTurnView.Turn? {
        swing.value(.hipTurnBackswing).map {
            .init(top: $0, impact: swing.value(.hipTurnAtImpact), curve: swing.hipTurn,
                  backswing: swing.timeline.top - swing.timeline.takeaway, downswing: swing.timeline.impact - swing.timeline.top)
        }
    }

    private var hips: some View {
        Chapter(number: 3, title: "Hips", explanation: "How far your hips turn from address, estimated from the phone in your pocket or on your belt. A phone in a pocket partly follows your leg, so compare your own swings instead of aiming for an exact number. Replay runs at real speed; swings recorded before the turn itself was saved move evenly between address, top and impact. Pro adds the range that is typical among tour players, where a reliable number was found.\n\nSway stays empty, because a phone in a pocket cannot measure sideways movement as a distance.") {
            if has(.hipTurnBackswing) {
                stepper
                StatStrip(groups: [
                    .init(title: "turn", cells: [cell("Top", .hipTurnBackswing) { _ in "away" }, cell("Impact", .hipTurnAtImpact) { $0 >= 0 ? "open" : "closed" }]),
                    .init(title: "sway", cells: [StatCell(label: "Top", note: "not measured"), StatCell(label: "Impact", note: "not measured")]),
                ])
                if let top = value(.hipTurnBackswing) {
                    let shown = HipTurnView.Turn(top: top, impact: value(.hipTurnAtImpact))
                    HipTurnView(turns: (swing.map { [$0] } ?? counted).compactMap(turn), average: shown, handedness: settings.handedness,
                                stroke: club.stroke)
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
                StatStrip(cells: [cell("At impact", .headPeakRotationAtImpact), cell("Nod", .headPitchRange), cell("Stability", .headStability)])
                if has(.headPeakRotationAtImpact) {
                    HStack { Spacer(); ProToggle(.head) }.padding(.bottom, -8)
                    BySwingChart(title: "Head turn by swing", unit: "Degrees at est. impact", kind: .headPeakRotationAtImpact, swings: counted,
                                 guide: target.maxHeadRotationDegrees.map { ($0, "Your limit") }, selection: $picked)
                    if showsProHead { noPro }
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
    @ScaledMetric(relativeTo: .subheadline) private var row = 20.0

    var body: some View {
        Canvas { context, size in
            let end = backswing + downswing, longest = max(1.75, end + 0.35)
            func x(_ t: Double) -> Double { t / longest * size.width }
            let bar = row + 2, axis = bar + 9, pen = Pen(context: context)
            func text(_ words: String, _ at: CGPoint, _ anchor: UnitPoint, _ font: Font = .aside) {
                context.draw(Text(words).font(font).foregroundStyle(Palette.inkSecondary), at: at, anchor: anchor)
            }
            context.fill(Path(CGRect(x: 0, y: bar, width: x(backswing), height: 7)), with: .color(Palette.backswing))
            context.fill(Path(CGRect(x: x(backswing), y: bar, width: x(downswing), height: 7)), with: .color(Palette.downswing))
            pen.line([CGPoint(x: 0, y: axis), CGPoint(x: size.width, y: axis)], Palette.neutralMark, width: 1)
            for t in stride(from: 0, through: longest, by: 0.25) {
                let isHalf = (t * 2).rounded() == t * 2
                pen.line([CGPoint(x: x(t), y: axis), CGPoint(x: x(t), y: axis + (isHalf ? 5 : 3))], Palette.neutralMark, width: 1)
                if isHalf, t > 0 { text(String(format: "%.1f", t), CGPoint(x: x(t), y: axis + 7), .top, .label) }
            }
            text("back", CGPoint(x: 0, y: bar - 2), .bottomLeading)
            text("down", CGPoint(x: x(backswing), y: bar - 2), .bottomLeading)
            text("impact", CGPoint(x: x(end) + 5, y: bar + 4), .leading)
        }
        .frame(height: 2 * row + 14)
        .accessibilityHidden(true)
    }
}
