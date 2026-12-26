import SwiftUI
import SwingCore

/// Hips seen from above: address dashed, the top in blue, estimated impact in rust. The sideways scale stays empty,
/// because a phone cannot measure how far the hips move.
struct HipTurnView: View {
    struct Turn: Hashable {
        /// Degrees away from the target at the top.
        var top: Double
        /// Degrees open at impact; negative is still turned away.
        var impact: Double?
        /// The recorded motion, when there is one.
        var curve: HipTurnCurve?
        /// Seconds.
        var backswing = 0.8
        var downswing = 0.27

        /// Degrees away from the target, some seconds after takeaway. Holds at impact.
        func away(at time: Double) -> Double {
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

    @State private var angle = Angle.downTheLine
    /// When the replay began.
    @State private var started: Date?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TimelineView(.animation(paused: started == nil)) { timeline in
                let moving = started.map { start in turns.map { $0.away(at: timeline.date.timeIntervalSince(start)) } }
                HipDrawing(turns: turns, moving: moving, mirror: handedness.mirror, isFromAddress: angle == .address)
            }
                .frame(height: 260)
                .accessibilityElement()
                .accessibilityLabel(words)
                .accessibilityAddTraits(.isImage)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { legend }
                VStack(alignment: .leading, spacing: 4) { legend }
            }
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
    }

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
        .accessibilityHint("Shows the turn at its real speed")
    }

    private var words: String {
        let top = "Drawing: hips seen from above, turned \(Int(average.top.rounded())) degrees away from the target at the top"
        guard let impact = average.impact else { return top }
        return top + ", and \(Int(abs(impact).rounded())) degrees \(impact >= 0 ? "open" : "closed") at estimated impact"
    }

    private func cancel() { task?.cancel(); task = nil; started = nil }

    /// Every swing starts together and keeps its own pace, so a quick one reaches impact first.
    private func replay() {
        cancel()
        started = .now
        let longest = turns.map { $0.backswing + ($0.impact == nil ? 0 : $0.downswing) }.max() ?? 1
        task = Task {
            try? await Task.sleep(for: .seconds(longest + 0.1))
            if !Task.isCancelled { started = nil }
        }
    }
}

private struct HipDrawing: View {
    let turns: [HipTurnView.Turn]
    /// Degrees away from the target for each swing during a replay.
    let moving: [Double]?
    /// 1 for a right-hander, −1 for a left-hander.
    let mirror: Double
    let isFromAddress: Bool

    /// Half of the pelvis is 1, or 7.1 inches.
    private static let inch = 1 / 7.1

    var body: some View {
        Canvas { context, size in
            let pen = Pen(context: context), unit = min(size.height / 2.95, size.width / 3.6)
            let centre = CGPoint(x: size.width / 2 - (isFromAddress ? 0 : mirror * unit * 0.1), y: size.height / 2 + (isFromAddress ? unit * 0.15 : 0))
            /// From distances toward the target and toward the ball.
            func place(_ target: Double, _ ball: Double) -> CGPoint {
                isFromAddress ? CGPoint(x: centre.x - mirror * target * unit, y: centre.y - ball * unit)
                    : CGPoint(x: centre.x + mirror * ball * unit, y: centre.y - target * unit)
            }
            /// From distances toward the lead hip and the front of a body turned away from the target.
            func onBody(_ lead: Double, _ front: Double, _ degrees: Double) -> CGPoint {
                let a = degrees * .pi / 180
                return place(lead * cos(a) - front * sin(a), lead * sin(a) + front * cos(a))
            }
            func pelvis(_ degrees: Double) -> [CGPoint] {
                let r = 0.45
                let ends = (0...40).map { i -> CGPoint in
                    let a = Double(i) / 40 * .pi
                    return onBody(1 - r + r * sin(a), r * cos(a), degrees)
                } + (0...40).map { i -> CGPoint in
                    let a = Double(i) / 40 * .pi
                    return onBody(-(1 - r) - r * sin(a), -r * cos(a), degrees)
                }
                return ends + [ends[0]]
            }
            func hips(_ degrees: Double, _ color: Color, width: Double = 1.3) {
                pen.line(pelvis(degrees), color, width: width)
                pen.line([onBody(0, 0, degrees), onBody(0, 0.66, degrees)], color, width: width)
                pen.dot(onBody(0.86, 0, degrees), 4, color)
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
            pen.line(pelvis(0), Palette.inkSecondary, width: 1.3, dash: [3, 4])
            pen.line([place(0, 0), place(0, 0.6)], Palette.inkSecondary, width: 1, dash: [3, 4])
            pen.ring(onBody(0.86, 0, 0), 4, Palette.inkSecondary, width: 1.3)

            if let moving {
                for degrees in moving { hips(degrees, Palette.ink.opacity(0.8)) }
            } else {
                for turn in turns { if let impact = turn.impact { hips(-impact, Palette.downswing) } }
                for turn in turns { hips(turn.top, Palette.backswing) }
            }

            // Sideways scale in inches. Nothing is plotted on it.
            let scale = isFromAddress ? -1.12 : 1.38
            pen.line([place(-6 * Self.inch, scale), place(6 * Self.inch, scale)], Palette.inkSecondary, width: 1, dash: [1, 2])
            for inches in stride(from: -4.0, through: 4, by: 2) {
                let length = inches == 0 ? 0.08 : 0.045
                pen.line([place(inches * Self.inch, scale - length), place(inches * Self.inch, scale + length)], inches == 0 ? Palette.ink : Palette.inkSecondary, width: inches == 0 ? 2 : 1)
                if inches != 0 { label("\(Int(abs(inches)))", place(inches * Self.inch, scale + (isFromAddress ? -0.17 : 0.17)), .center, .label) }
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
