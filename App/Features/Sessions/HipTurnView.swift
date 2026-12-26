import SwiftUI
import SwingCore

/// Hips seen from above: address dashed, the top in blue, estimated impact in persimmon. Only turn is drawn, because
/// a phone cannot measure how far the hips move sideways.
struct HipTurnView: View {
    struct Turn: Hashable {
        /// Degrees away from the target at the top.
        var top: Double
        /// Degrees open at impact; negative is still turned away.
        var impact: Double?
    }

    let turn: Turn
    /// Every swing behind an average, drawn faintly.
    var others: [Turn] = []
    /// Seconds, for replaying at a true rhythm.
    let backswing: Double
    let downswing: Double
    let handedness: Handedness

    /// Degrees away from the target during a replay.
    @State private var replayed: Double?
    @State private var task: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Hips from above").font(.cardHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: replay) { Label("Replay", systemImage: "play.fill").font(.aside.weight(.semibold)).frame(minHeight: 44).contentShape(.rect) }
                    .accessibilityHint("Shows the turn at a quarter of its real speed")
            }
            HipDrawing(turn: turn, others: others, moving: replayed ?? 0, isReplaying: replayed != nil, mirror: handedness.mirror)
                .frame(height: 220)
                .background(Palette.inset, in: .rect(cornerRadius: 12))
                .accessibilityElement()
                .accessibilityLabel(words)
                .accessibilityAddTraits(.isImage)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { legend }
                VStack(alignment: .leading, spacing: 4) { legend }
            }
            .font(.caption).foregroundStyle(Palette.inkSecondary)
            Text("The dot marks your lead hip.").font(.caption).foregroundStyle(Palette.inkSecondary)
        }
        .onChange(of: turn) { cancel() }
        .onDisappear(perform: cancel)
    }

    @ViewBuilder private var legend: some View {
        LegendItem(color: Palette.neutralMark, text: "Address")
        LegendItem(color: Palette.backswing, text: "Top")
        if turn.impact != nil { LegendItem(color: Palette.downswing, text: "Est. impact") }
    }

    private var words: String {
        let top = "Drawing: hips seen from above, turned \(Int(turn.top.rounded())) degrees away from the target at the top"
        guard let impact = turn.impact else { return top }
        return top + ", and \(Int(abs(impact).rounded())) degrees \(impact >= 0 ? "open" : "closed") at estimated impact"
    }

    private func cancel() { task?.cancel(); task = nil; replayed = nil }

    private func replay() {
        cancel()
        replayed = 0
        let back = max(0.2, backswing) * 4, down = max(0.1, downswing) * 4
        task = Task {
            @MainActor func turn(to angle: Double, over seconds: Double) async throws {
                withAnimation(reducesMotion ? nil : .easeInOut(duration: seconds)) { replayed = angle }
                try await Task.sleep(for: .seconds(seconds))
            }
            do {
                try await Task.sleep(for: .milliseconds(300))
                try await turn(to: self.turn.top, over: back)
                if let impact = self.turn.impact { try await turn(to: -impact, over: down) }
                try await Task.sleep(for: .seconds(1))
                replayed = nil
            } catch {}
        }
    }
}

private struct HipDrawing: View, Animatable {
    let turn: HipTurnView.Turn
    let others: [HipTurnView.Turn]
    nonisolated var moving: Double
    let isReplaying: Bool
    /// 1 with the target on the right, −1 on the left.
    let mirror: Double

    nonisolated var animatableData: Double { get { moving } set { moving = newValue } }

    var body: some View {
        Canvas { context, size in
            let pen = Pen(context: context), centre = CGPoint(x: size.width / 2, y: size.height / 2 + 6)
            let half = min(size.width * 0.27, size.height * 0.36)
            // The golfer faces the bottom edge. Turning away from the target is clockwise for a right-hander.
            func place(_ x: Double, _ y: Double, _ degrees: Double) -> CGPoint {
                let a = degrees * .pi / 180
                return CGPoint(x: centre.x + mirror * (x * cos(a) - y * sin(a)) * half, y: centre.y + (x * sin(a) + y * cos(a)) * half)
            }
            func belt(_ degrees: Double) -> [CGPoint] {
                (0...48).map { i in let t = Double(i) / 48 * 2 * .pi; return place(cos(t), 0.42 * sin(t), degrees) }
            }
            func hips(_ degrees: Double, _ color: Color, fill: Double = 0.1) {
                var shape = Path(); shape.addLines(belt(degrees)); shape.closeSubpath()
                context.fill(shape, with: .color(color.opacity(fill)))
                pen.line(belt(degrees), color, width: 3)
                pen.line([place(0, 0.42, degrees), place(0, 0.68, degrees)], color, width: 3)
                pen.dot(place(1, 0, degrees), 6, color)
            }
            pen.line([CGPoint(x: 14, y: centre.y), CGPoint(x: size.width - 14, y: centre.y)], Palette.line, width: 1)
            pen.line(belt(0), Palette.neutralMark, width: 2, dash: [4, 6])
            if isReplaying {
                hips(moving, moving >= 0 ? Palette.backswing : Palette.downswing, fill: 0.2)
            } else {
                for other in others {
                    pen.line([place(-1, 0, other.top), place(1, 0, other.top)], Palette.backswing.opacity(0.22), width: 2)
                    if let impact = other.impact { pen.line([place(-1, 0, -impact), place(1, 0, -impact)], Palette.downswing.opacity(0.22), width: 2) }
                }
                hips(turn.top, Palette.backswing)
                if let impact = turn.impact { hips(-impact, Palette.downswing) }
            }
            let edge = mirror > 0 ? size.width - 14 : 14
            pen.arrowhead(at: CGPoint(x: edge - mirror * 6, y: centre.y), angle: mirror > 0 ? 0 : 180, Palette.ink, size: 9)
            context.draw(Text("Target").font(.aside).foregroundStyle(Palette.ink), at: CGPoint(x: edge, y: centre.y - 18), anchor: mirror > 0 ? .trailing : .leading)
            context.draw(Text("Ball side").font(.aside).foregroundStyle(Palette.inkSecondary), at: CGPoint(x: 14, y: size.height - 14), anchor: .leading)
        }
    }
}
