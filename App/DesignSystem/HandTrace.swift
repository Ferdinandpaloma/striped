import SwiftUI
import SwingCore

/// Estimated hand path, ready to draw. x grows toward the viewer's right and y grows upward.
struct HandTrace: Hashable {
    var back: [CGPoint]
    var down: [CGPoint]
    var after: [CGPoint]

    init(_ sketch: PathSketch, handedness: Handedness) {
        // The sketch runs toward the target, which is on the viewer's right for a right-handed golfer seen from the front.
        let points = zip(sketch.x, sketch.y).map { CGPoint(x: Double($0) * handedness.mirror, y: Double($1)) }
        back = Array(points[...sketch.top])
        down = Array(points[sketch.top...sketch.impact])
        after = Array(points[sketch.impact...])
    }

    init?(_ motion: SwingMotion) {
        guard motion.hands.count >= 4 else { return nil }
        let top = motion.relative(.top), impact = motion.relative(.impact)
        func points(_ range: ClosedRange<Double>) -> [CGPoint] { motion.hands.filter { range.contains($0.time) }.map { CGPoint(x: $0.x, y: $0.y) } }
        back = points(0...max(0, top))
        down = points(top...max(top, impact))
        after = points(impact...max(impact, motion.span.upperBound))
    }

    var bounds: CGRect {
        let all = back + down + after
        guard let first = all.first else { return .zero }
        return all.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }
}

/// Backswing under, downswing over, follow-through dashed. Shape only, so there is no scale.
struct HandTraceView: View {
    let trace: HandTrace
    var isOnSlate = false

    var body: some View {
        Canvas { context, size in
            let bounds = trace.bounds
            let scale = min((size.width - 24) / max(bounds.width, 0.01), (size.height - 24) / max(bounds.height, 0.01))
            func place(_ p: CGPoint) -> CGPoint {
                CGPoint(x: size.width / 2 + (p.x - bounds.midX) * scale, y: size.height / 2 - (p.y - bounds.midY) * scale)
            }
            let pen = Pen(context: context)
            pen.line(trace.after.map(place), isOnSlate ? Palette.onSlateSecondary : Palette.neutralMark, width: 2, dash: [3, 5])
            pen.line(trace.back.map(place), isOnSlate ? Palette.slateBackswing : Palette.backswing, width: 9)
            pen.line(trace.down.map(place), isOnSlate ? Palette.slateDownswing : Palette.downswing, width: 3.5)
            if let impact = trace.down.last {
                pen.dot(place(impact), 7, isOnSlate ? Palette.slate : Palette.card)
                pen.dot(place(impact), 5, isOnSlate ? Palette.onSlate : Palette.ink)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Estimated hand path, blue going back and orange coming down")
        .accessibilityAddTraits(.isImage)
    }
}

/// Several swings on one scale, so that a wandering path shows as a wide band.
struct HandPathsView: View {
    let traces: [HandTrace]

    var body: some View {
        if traces.count == 1 { HandTraceView(trace: traces[0]) } else {
            Canvas { context, size in
                let bounds = traces.dropFirst().reduce(traces.first?.bounds ?? .zero) { $0.union($1.bounds) }
                let scale = min((size.width - 24) / max(bounds.width, 0.01), (size.height - 24) / max(bounds.height, 0.01))
                func place(_ p: CGPoint) -> CGPoint {
                    CGPoint(x: size.width / 2 + (p.x - bounds.midX) * scale, y: size.height / 2 - (p.y - bounds.midY) * scale)
                }
                let pen = Pen(context: context)
                for trace in traces { pen.line(trace.back.map(place), Palette.backswing.opacity(0.45), width: 2.5) }
                for trace in traces { pen.line(trace.down.map(place), Palette.downswing.opacity(0.6), width: 2.5) }
                for trace in traces { if let impact = trace.down.last { pen.dot(place(impact), 3.5, Palette.ink) } }
            }
            .accessibilityElement()
            .accessibilityLabel("Estimated hand paths of \(traces.count) swings, blue going back and orange coming down")
            .accessibilityAddTraits(.isImage)
        }
    }
}

/// How far a stroke goes through compared with back, drawn either side of the ball.
struct StrokeBalanceView: View {
    let balance: Metric

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(balance.kind.displayName).foregroundStyle(Palette.ink)
                Spacer()
                Text(balance.kind.formatted(balance.value)).font(.figure).monospacedDigit().foregroundStyle(Palette.ink)
            }
            GeometryReader { proxy in
                let half = proxy.size.width / 2 - 8, longest = max(1, balance.value)
                HStack(spacing: 4) {
                    UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6).fill(Palette.backswing)
                        .frame(width: half / longest).frame(width: half, alignment: .trailing)
                    Circle().fill(Palette.ink).frame(width: 8, height: 8)
                    UnevenRoundedRectangle(bottomTrailingRadius: 6, topTrailingRadius: 6).fill(Palette.downswing)
                        .frame(width: half * max(0, balance.value) / longest).frame(width: half, alignment: .leading)
                }
            }
            .frame(height: 12)
            .accessibilityHidden(true)
            Text(words).font(.subheadline).foregroundStyle(Palette.inkSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var words: String {
        switch balance.value {
        case ..<0.9: "Shorter through than back."
        case 0.9...1.1: "About the same length back and through."
        default: "Longer through than back."
        }
    }
}
