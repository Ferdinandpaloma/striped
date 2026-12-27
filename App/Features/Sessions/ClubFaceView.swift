import SwiftUI
import SwingAnalytics
import SwingCore
import SwingSession

/// The likely club face at impact, guessed from the forearm, with the marking that teaches it the golfer's own square.
struct ClubFaceSection: View {
    /// Counted swings with one club.
    let swings: [SwingRecord]
    /// nil shows the average.
    let picked: SwingRecord?
    let club: Club
    let settings: UserSettings
    @Environment(SessionLibrary.self) private var library
    @State private var isMarking = LaunchOptions.has("-markShots")

    var body: some View {
        if let family = FaceCalibration.Family(club) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Club face at impact").font(.cardHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                let measured = swings.filter { isOnLeadArm($0) && $0.metric(.wristRotationAtImpact) != nil }
                if measured.isEmpty {
                    Text(settings.watchIsOnLeadWrist ? "No forearm rotation was measured at impact, so there is nothing to estimate the face from."
                         : "This needs your watch on your lead wrist, the \(settings.handedness.leadWrist == .left ? "left" : "right") one.")
                        .foregroundStyle(Palette.inkSecondary)
                } else {
                    let calibration = calibration(family)
                    if let estimate = calibration.estimate(picked.map { [$0] } ?? measured) {
                        result(estimate, calibration)
                    } else {
                        Text("Forearm rotation at impact was not measured for this swing.").foregroundStyle(Palette.inkSecondary)
                    }
                    Button("Mark where shots started") { isMarking = true }
                        .buttonStyle(SecondaryButtonStyle())
                        .sheet(isPresented: $isMarking) { StartLineSheet(swings: measured, calibration: calibration, family: family) }
                }
            }
        }
    }

    private func isOnLeadArm(_ swing: SwingRecord) -> Bool {
        settings.watchIsOnLeadWrist || swing.metric(.wristRotationAtImpact)?.sources.contains(.externalLeadArm) == true
    }

    /// From every session of the same kind, real or simulated.
    private func calibration(_ family: FaceCalibration.Family) -> FaceCalibration {
        let isSimulated = swings.first?.isSimulated ?? false
        // The swings on this screen are newer than the library just after a mark.
        let shown = Set(swings.map(\.id))
        let others = library.sessions.flatMap(\.swings).filter {
            $0.startLine != nil && $0.isSimulated == isSimulated && !shown.contains($0.id) && FaceCalibration.Family($0.club) == family
        }
        return FaceCalibration((others + swings).filter(isOnLeadArm), handedness: settings.handedness)
    }

    @ViewBuilder private func result(_ estimate: FaceEstimate, _ calibration: FaceCalibration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) { verdict(estimate) }
                VStack(alignment: .leading, spacing: 6) { verdict(estimate) }
            }
            Text("Estimated from wrist rotation" + (picked == nil && swings.count > 1 ? ", average of your swings" : ""))
                .font(.aside).foregroundStyle(Palette.inkSecondary)
        }
        .accessibilityElement(children: .combine)
        ClubFaceDrawing(call: estimate.call, mirror: settings.handedness.mirror)
            .frame(height: 210)
            .accessibilityElement()
            .accessibilityLabel(estimate.call.map { "Illustration: club face from above, \($0.rawValue) to the target line" }
                                ?? "Illustration: a square club face for reference only")
            .accessibilityAddTraits(.isImage)
        Text("Illustration, not a measured club face").font(.aside).foregroundStyle(Palette.inkSecondary)
        if let reason = reason(estimate, calibration) {
            Text(reason).font(.subheadline).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func verdict(_ estimate: FaceEstimate) -> some View {
        Text(estimate.call.map { "Likely \($0.rawValue)" } ?? "Not sure").font(.screenHeading).foregroundStyle(Palette.ink)
        if !estimate.isCalibrated { StatusChip(text: "Low confidence", symbol: "exclamationmark.triangle", tone: .caution) }
    }

    private func reason(_ estimate: FaceEstimate, _ calibration: FaceCalibration) -> String? {
        switch (estimate.doubt, calibration.state) {
        case (.marksDisagree, _): "Your marked shots do not follow your wrist rotation, so it cannot tell you about the face. More marks may help."
        case (.tooClose, .needsMarks): "Your own square is not known yet. " + StartLineSheet.progress(calibration)
        case (.tooClose, _) where picked != nil: "Your forearm turns so fast at impact that a tiny timing error could change the answer. The average of your swings is steadier."
        case (.tooClose, _): "The possible error is too large to call it."
        case (nil, .needsMarks): StartLineSheet.progress(calibration)
        case (nil, _): nil
        }
    }
}

/// From above, with the target at the top. The tilt is the same for every open or closed face, because the size is not known.
private struct ClubFaceDrawing: View {
    /// nil draws only the square reference.
    let call: FaceCall?
    /// 1 for a right-hander, −1 for a left-hander.
    let mirror: Double

    var body: some View {
        Canvas { context, size in
            let pen = Pen(context: context), unit = size.height / 210
            let face = CGPoint(x: size.width / 2, y: 104 * unit)
            /// Toe is away from the golfer, who stands on the left as a right-hander. Clockwise is open for a right-hander.
            func place(toe: Double, back: Double, turned degrees: Double) -> CGPoint {
                let a = degrees * .pi / 180, x = mirror * toe
                return CGPoint(x: face.x + (x * cos(a) - back * sin(a)) * unit, y: face.y + (x * sin(a) + back * cos(a)) * unit)
            }
            func head(_ degrees: Double) -> [CGPoint] {
                // A straight face, a rounded back, and the hosel at the heel.
                let back = (0...24).map { i -> CGPoint in
                    let a = Double(i) / 24 * .pi
                    return place(toe: 46 * cos(a), back: 9 + 38 * sin(a), turned: degrees)
                }
                return [place(toe: -46, back: 0, turned: degrees), place(toe: 46, back: 0, turned: degrees)] + back + [place(toe: -46, back: 0, turned: degrees)]
            }
            func label(_ text: String, _ at: CGPoint, _ anchor: UnitPoint, _ color: Color = Palette.inkSecondary) {
                context.draw(Text(text).font(.aside).foregroundStyle(color), at: at, anchor: anchor)
            }

            pen.line([CGPoint(x: face.x, y: 8 * unit), CGPoint(x: face.x, y: size.height - 8 * unit)], Palette.inkSecondary, width: 1, dash: [2, 4])
            pen.arrowhead(at: CGPoint(x: face.x, y: 10 * unit), angle: -90, Palette.inkSecondary, size: 9)
            label("target", CGPoint(x: face.x - mirror * 12, y: 12 * unit), mirror > 0 ? .trailing : .leading)

            let degrees: Double = switch call { case .open: mirror * 16; case .closed: -mirror * 16; default: 0 }
            if call != nil {
                var shape = Path(); shape.addLines(head(degrees)); shape.closeSubpath()
                context.fill(shape, with: .color(Palette.shade))
                pen.line(head(degrees), Palette.ink, width: 1.3)
                pen.line([place(toe: -44, back: 7, turned: degrees), place(toe: -84, back: 13, turned: degrees)], Palette.ink, width: 5)
                pen.line([place(toe: -46, back: 0, turned: degrees), place(toe: 46, back: 0, turned: degrees)], Palette.downswing, width: 4.5)
                // Where the face points.
                pen.line([place(toe: 0, back: -18, turned: degrees), place(toe: 0, back: -62, turned: degrees)], Palette.downswing, width: 1.6)
                pen.arrowhead(at: place(toe: 0, back: -64, turned: degrees), angle: degrees - 90, Palette.downswing, size: 9)
            }
            // Without its front edge, which the longer line below draws; two dashed lines on top of each other look solid.
            pen.line(Array(head(0).dropFirst()), Palette.inkSecondary, width: 1.2, dash: [4, 4])
            pen.line([place(toe: -58, back: 0, turned: 0), place(toe: 58, back: 0, turned: 0)], Palette.inkSecondary, width: 1.2, dash: [4, 4])
            pen.dot(CGPoint(x: face.x, y: face.y - 10 * unit), 7 * unit, Palette.card)
            pen.ring(CGPoint(x: face.x, y: face.y - 10 * unit), 7 * unit, Palette.ink, width: 1.3)
            label("square", CGPoint(x: face.x + mirror * 64 * unit, y: face.y), mirror > 0 ? .leading : .trailing)
            if let call, call != .square {
                let tip = place(toe: 0, back: -64, turned: degrees), side = degrees > 0 ? 1.0 : -1
                label("face", CGPoint(x: tip.x + side * 10, y: tip.y), side > 0 ? .leading : .trailing, Palette.ink)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

/// Left, straight or right. Choosing the marked one again clears it.
struct StartLinePicker: View {
    let swing: SwingRecord
    @Environment(PracticeController.self) private var controller

    var body: some View {
        HStack(spacing: 6) {
            ForEach(StartLine.allCases, id: \.self) { line in
                let isMarked = swing.startLine == line
                Button { Task { await controller.setStartLine(isMarked ? nil : line, swing: swing) } } label: {
                    Label(line.name, systemImage: isMarked ? "checkmark" : line.symbol).labelStyle(TightLabelStyle())
                        .font(.label).foregroundStyle(isMarked ? Palette.onAccent : Palette.ink)
                        .padding(.horizontal, 6).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 44)
                        .background(isMarked ? Palette.accent : Palette.inset, in: .rect(cornerRadius: 8))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line) }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Swing \(swing.index) started \(line.name.lowercased())")
                .accessibilityAddTraits(isMarked ? .isSelected : [])
            }
        }
    }
}

extension StartLine {
    var name: String { switch self { case .left: "Left"; case .straight: "Straight"; case .right: "Right" } }
    var symbol: String { switch self { case .left: "arrow.up.left"; case .straight: "arrow.up"; case .right: "arrow.up.right" } }
}

private struct StartLineSheet: View {
    let swings: [SwingRecord]
    let calibration: FaceCalibration
    let family: FaceCalibration.Family
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Page {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Mark where each ball started, not where it curved to. The start mostly follows the club face, so your straight shots show what square looks like on your wrist.")
                    Text(Self.progress(calibration)).font(.subheadline).foregroundStyle(Palette.inkSecondary)
                    Text("\(family == .woods ? "Driver and fairway woods" : "Hybrids, irons and wedges") share these marks. Skip shots you hit off the toe or heel.")
                        .font(.subheadline).foregroundStyle(Palette.inkSecondary)
                }
                .foregroundStyle(Palette.ink)
                Card(spacing: 12) {
                    ForEach(swings) { swing in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Swing \(swing.index)").font(.figure).foregroundStyle(Palette.ink)
                            StartLinePicker(swing: swing)
                        }
                        if swing.id != swings.last?.id { Divider().overlay(Palette.line) }
                    }
                }
            }
            .navigationTitle("Starting direction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Palette.accent)
        .handlesErrorsInline()
    }

    static func progress(_ calibration: FaceCalibration) -> String {
        switch calibration.state {
        case .ready: return "Calibrated from \(calibration.shots) marked shots."
        case .disagrees: return "\(calibration.shots) shots marked, but they do not follow your wrist rotation."
        case .needsMarks:
            var missing: [String] = []
            if calibration.straight < FaceCalibration.straightNeeded { missing.append("\(FaceCalibration.straightNeeded) straight ones") }
            if calibration.side < FaceCalibration.sideNeeded { missing.append("\(FaceCalibration.sideNeeded) that started left or right") }
            let need = missing.isEmpty ? "" : ", with at least " + missing.formatted(.list(type: .and))
            return "\(calibration.shots) of \(FaceCalibration.shotsNeeded) shots marked. It needs \(FaceCalibration.shotsNeeded)\(need)."
        }
    }
}
