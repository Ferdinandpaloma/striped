import SwiftUI
import SwingCamera
import SwingCore

/// Hips seen from above: address dashed, the top in blue, estimated impact in rust. A phone in a pocket measures only the
/// turn and a camera only the sway, so either can be missing; the sideways scale is empty without sway.
struct HipTurnView: View {
    struct Turn: Hashable {
        /// Degrees away from the target at the top. nil when only sway was measured.
        var top: Double?
        /// Degrees open at impact; negative is still turned away.
        var impact: Double?
        /// The recorded motion, when there is one.
        var curve: HipTurnCurve?
        /// Seconds.
        var backswing = 0.8
        var downswing = 0.27
        var sway: CameraSway?

        var hasImpact: Bool { impact != nil || sway?.impact != nil }
        /// Degrees away from the target, and inches toward it.
        fileprivate struct Pose { var away = 0.0, sway = 0.0 }
        fileprivate var atTop: Pose { Pose(away: top ?? 0, sway: sway?.top ?? 0) }
        fileprivate var atImpact: Pose? { hasImpact ? Pose(away: -(impact ?? 0), sway: sway?.impact ?? 0) : nil }
        fileprivate func pose(at time: Double) -> Pose { Pose(away: away(at: time), sway: sway?.inches(at: time) ?? 0) }

        /// Degrees away from the target, some seconds after takeaway. Holds at impact.
        func away(at time: Double) -> Double {
            guard let top else { return 0 }
            if let curve { return -curve.value(at: time / max(0.1, backswing + downswing)) }
            func ease(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * (3 - 2 * x) }
            guard time > backswing, let impact else { return top * ease(time / max(0.1, backswing)) }
            return top - (top + impact) * ease((time - backswing) / max(0.1, downswing))
        }
    }
    enum Angle: String, CaseIterable { case downTheLine = "Down the line", address = "At address" }

    /// One swing, or every swing behind an average.
    let turns: [Turn]
    /// What the drawing is described as.
    let average: Turn
    let handedness: Handedness
    var stroke = StrokeType.full

    @AppStorage(ProGraphic.hips.key) private var showsPro = false
    @State private var angle = LaunchOptions.has("-atAddress") ? Angle.address : .downTheLine
    /// When the replay began.
    @State private var started: Date?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Spacer(); ProToggle(.hips) }.padding(.bottom, -8)
            TimelineView(.animation(paused: started == nil)) { timeline in
                let elapsed = started.map { timeline.date.timeIntervalSince($0) }
                let moving = elapsed.map { time in turns.map { $0.pose(at: time) } }
                // The range is known only for impact, so a replay shows it when the swing gets there.
                let isAtImpact = elapsed.map { $0 >= longest } ?? true
                HipDrawing(turns: turns, moving: moving, pro: showsPro && isAtImpact ? pro : nil, mirror: handedness.mirror, isFromAddress: angle == .address)
            }
                .frame(height: 260)
                .accessibilityElement()
                .accessibilityLabel(words)
                .accessibilityAddTraits(.isImage)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { legend }
                VStack(alignment: .leading, spacing: 4) { legend }
            }
            if showsPro { ProNotes(lines: proLines, source: pro == nil ? nil : "Green band: typical range of 94 tour players with a driver, measured from the target line. Yours is from address. Typical, not proven better.") }
            Text("Seen from above · pelvis drawn 14.2 in. wide").font(.aside).foregroundStyle(Palette.inkSecondary)
            ViewThatFits(in: .horizontal) {
                HStack { controls }
                VStack(alignment: .leading) { controls }
            }
        }
        .onChange(of: turns) { cancel() }
        .onDisappear(perform: cancel)
    }

    @ViewBuilder private var legend: some View {
        key("address", Palette.inkSecondary, dash: [4, 3])
        key("top", Palette.backswing)
        key("impact", Palette.downswing)
        if showsPro, pro != nil { key("pro impact", Palette.good) }
    }

    /// Only for a turn that was measured: a camera sees sway alone.
    private var pro: ProRange? { turns.contains { $0.impact != nil } ? .typical(.hipTurnAtImpact, stroke: stroke) : nil }

    private var proLines: [ProNotes.Line] {
        [.init(position: "Address", text: "The starting point for both"),
         .init(position: "Top", text: ProNotes.noData),
         .init(position: "Impact", text: average.impact.flatMap { value in pro?.comparison(turn: value) } ?? ProNotes.noData),
         .init(position: "Finish", text: ProNotes.noData)]
    }

    private var longest: Double { turns.map { $0.backswing + ($0.hasImpact ? $0.downswing : 0) }.max() ?? 1 }

    private func key(_ name: String, _ color: Color, dash: [CGFloat] = []) -> some View {
        HStack(spacing: 6) {
            Path { $0.move(to: CGPoint(x: 0, y: 1)); $0.addLine(to: CGPoint(x: 15, y: 1)) }
                .stroke(color, style: .init(lineWidth: 2, dash: dash)).frame(width: 15, height: 2).accessibilityHidden(true)
            Text(name).font(.aside).foregroundStyle(Palette.inkSecondary)
        }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 0) {
            ForEach(Angle.allCases, id: \.self) { option in
                let isSelected = option == angle
                Button { angle = option } label: {
                    Text(option.rawValue).font(.label).foregroundStyle(isSelected ? Palette.onAccent : Palette.ink)
                        .padding(.horizontal, 11).frame(minHeight: 30)
                        .background(isSelected ? Palette.accent : .clear, in: .capsule)
                        .frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .background { Capsule().fill(Palette.shade).frame(height: 34) }
        Spacer(minLength: 8)
        Button(action: replay) {
            HStack(spacing: 5) {
                Image(systemName: "play.fill").font(.caption).accessibilityHidden(true)
                Text("Replay").font(.custom("Fraunces-SemiBoldItalic", size: 16, relativeTo: .subheadline)).underline()
            }
            .foregroundStyle(Palette.ink).frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the hips at their real speed")
    }

    private var words: String {
        var parts = ["Drawing: hips seen from above"]
        if let top = average.top { parts.append("turned \(Int(top.rounded())) degrees away from the target at the top") }
        if let impact = average.impact { parts.append("\(Int(abs(impact).rounded())) degrees \(impact >= 0 ? "open" : "closed") at estimated impact") }
        func inches(_ value: Double) -> String { String(format: "%.1f inches %@ the target", abs(value), value >= 0 ? "toward" : "away from") }
        if let sway = average.sway {
            parts.append("moved \(inches(sway.top)) at the top")
            if let impact = sway.impact { parts.append("\(inches(impact)) at estimated impact") }
        }
        if showsPro { parts.append(pro.map { "a hatched green band shows the typical pro range at impact, \(Int($0.low)) to \(Int($0.high)) degrees open" } ?? "there is no pro data") }
        return parts.formatted(.list(type: .and))
    }

    private func cancel() { task?.cancel(); task = nil; started = nil }

    /// Every swing starts together and keeps its own pace, so a quick one reaches impact first.
    private func replay() {
        cancel()
        started = .now
        let longest = longest
        task = Task {
            try? await Task.sleep(for: .seconds(longest + (showsPro && pro != nil ? 0.8 : 0.1)))
            if !Task.isCancelled { started = nil }
        }
    }
}

private struct HipDrawing: View {
    let turns: [HipTurnView.Turn]
    /// Where each swing's hips are during a replay.
    let moving: [HipTurnView.Turn.Pose]?
    /// Degrees open at impact among tour players. nil draws none.
    let pro: ProRange?
    /// 1 for a right-hander, −1 for a left-hander.
    let mirror: Double
    let isFromAddress: Bool

    /// Half of the pelvis is 1, or 7.1 inches.
    private nonisolated static let inch = 1 / 7.1

    var body: some View {
        Canvas { context, size in
            let pen = Pen(context: context), furthest = turns.flatMap { [$0.atTop.sway, $0.atImpact?.sway ?? 0] }.map(abs).max() ?? 0
            // Smaller when a wide sway would leave the drawing.
            let unit = min(size.height / max(2.95, 2.1 + 2 * min(12, furthest) * Self.inch), size.width / 3.6)
            let centre = CGPoint(x: size.width / 2 - (isFromAddress ? 0 : mirror * unit * 0.1), y: size.height / 2 + (isFromAddress ? unit * 0.03 : 0))
            /// From distances toward the target and toward the ball.
            func place(_ target: Double, _ ball: Double) -> CGPoint {
                isFromAddress ? CGPoint(x: centre.x - mirror * target * unit, y: centre.y - ball * unit)
                    : CGPoint(x: centre.x + mirror * ball * unit, y: centre.y - target * unit)
            }
            /// From distances toward the lead hip and the front of a body turned away from the target.
            func onBody(_ lead: Double, _ front: Double, _ pose: HipTurnView.Turn.Pose) -> CGPoint {
                let a = pose.away * .pi / 180
                return place(pose.sway * Self.inch + lead * cos(a) - front * sin(a), lead * sin(a) + front * cos(a))
            }
            func pelvis(_ pose: HipTurnView.Turn.Pose) -> [CGPoint] {
                let r = 0.45
                let ends = (0...40).map { i -> CGPoint in
                    let a = Double(i) / 40 * .pi
                    return onBody(1 - r + r * sin(a), r * cos(a), pose)
                } + (0...40).map { i -> CGPoint in
                    let a = Double(i) / 40 * .pi
                    return onBody(-(1 - r) - r * sin(a), -r * cos(a), pose)
                }
                return ends + [ends[0]]
            }
            func hips(_ pose: HipTurnView.Turn.Pose, _ color: Color, width: Double = 1.3) {
                pen.line(pelvis(pose), color, width: width)
                pen.line([onBody(0, 0, pose), onBody(0, 0.66, pose)], color, width: width)
                pen.dot(onBody(0.86, 0, pose), 4, color)
            }
            func label(_ text: String, _ at: CGPoint, _ anchor: UnitPoint = .center, _ font: Font = .aside) {
                context.draw(Text(text).font(font).foregroundStyle(Palette.inkSecondary), at: at, anchor: anchor)
            }

            // Feet, toes toward the ball and turned out a little.
            for side in [1.0, -1] {
                let heel = place(side * 0.98, -0.28), toe = place(side * 1.22, 0.6)
                pen.line([heel, toe], Palette.shade, width: unit * 0.4)
                pen.line([place(side * 1.13, 0.27), toe], Palette.shade, width: unit * 0.47)
            }
            let address = HipTurnView.Turn.Pose()
            pen.line(pelvis(address), Palette.inkSecondary, width: 1.3, dash: [3, 4])
            pen.line([place(0, 0), place(0, 0.6)], Palette.inkSecondary, width: 1, dash: [3, 4])
            pen.ring(onBody(0.86, 0, address), 4, Palette.inkSecondary, width: 1.3)

            // Under the golfer's own outlines, and hatched so that it does not depend on its color. Sway has no pro range, so it stays centered.
            if let pro {
                var band = Path()
                for degrees in stride(from: pro.low, through: pro.high, by: 1) {
                    band.addLines(pelvis(.init(away: -degrees)))
                    band.closeSubpath()
                }
                context.fill(band, with: .color(Palette.good.opacity(0.17)))
                var clipped = context
                clipped.clip(to: band)
                let hatch = Pen(context: clipped), box = band.boundingRect
                for x in stride(from: box.minX - box.height, through: box.maxX, by: 8) {
                    hatch.line([CGPoint(x: x, y: box.maxY), CGPoint(x: x + box.height, y: box.minY)], Palette.good.opacity(0.4), width: 1)
                }
                let middle = HipTurnView.Turn.Pose(away: -pro.middle)
                pen.line(pelvis(middle), Palette.good, width: 2.6)
                pen.line([onBody(0, 0, middle), onBody(0, 0.78, middle)], Palette.good, width: 2.6)
                context.draw(Text("pro").font(.aside).foregroundStyle(Palette.good), at: onBody(-1.2, 0, middle)) // clear of the golfer's own marks
            }

            if let moving {
                for pose in moving { hips(pose, Palette.ink.opacity(0.8)) }
            } else {
                for turn in turns { if let impact = turn.atImpact { hips(impact, Palette.downswing) } }
                for turn in turns { hips(turn.atTop, Palette.backswing) }
            }

            // Sideways scale in inches.
            let scale = isFromAddress ? -1.12 : 1.38
            pen.line([place(-6 * Self.inch, scale), place(6 * Self.inch, scale)], Palette.inkSecondary, width: 1, dash: [1, 2])
            for inches in stride(from: -4.0, through: 4, by: 2) {
                let length = inches == 0 ? 0.08 : 0.045
                pen.line([place(inches * Self.inch, scale - length), place(inches * Self.inch, scale + length)], inches == 0 ? Palette.ink : Palette.inkSecondary, width: inches == 0 ? 2 : 1)
                if inches != 0 { label("\(Int(abs(inches)))", place(inches * Self.inch, scale + (isFromAddress ? -0.17 : 0.17)), .center, .label) }
            }
            if moving == nil {
                // Clamped to the ends of the scale, which would otherwise run into its labels.
                func mark(_ inches: Double, _ color: Color) { pen.dot(place(min(6, max(-6, inches)) * Self.inch, scale), 3.5, color) }
                for turn in turns {
                    if let sway = turn.sway { mark(sway.top, Palette.backswing) }
                    if let impact = turn.sway?.impact { mark(impact, Palette.downswing) }
                }
            }
            if isFromAddress {
                label("in.", place(-7.6 * Self.inch, scale), .center, .label)
                label(mirror > 0 ? "← target" : "target →", place(1.35, 0.95))
                label("lead hip", place(1.42, 0)); label("trail hip", place(-1.42, 0))
            } else {
                label("in.", place(-7.4 * Self.inch, scale), .center, .label)
                label("target ↑", place(0.98, scale + 0.05))
                label("lead hip", place(0.86, -0.72), mirror > 0 ? .trailing : .leading)
                label("trail hip", place(-0.86, -0.72), mirror > 0 ? .trailing : .leading)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}
