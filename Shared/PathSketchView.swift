import SwiftUI
import SwingCore

/// The estimated hand path of one swing: backswing, downswing, then a faint follow-through. Shape only.
/// Also compiled into the watch app through a link in `Watch/UI`.
struct PathSketchView: View {
    let path: PathSketch
    let backswing: Color
    let downswing: Color
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            segment(path.impact, path.x.count - 1).stroke(.gray.opacity(0.7), style: style)
            segment(0, path.top).stroke(backswing, style: style)
            segment(path.top, path.impact).stroke(downswing, style: style)
        }
        .aspectRatio(1.2, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Estimated hand path")
    }

    private var style: StrokeStyle { StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round) }
    private func segment(_ from: Int, _ to: Int) -> SketchLine { SketchLine(path: path, from: from, to: to, inset: lineWidth / 2) }
}

/// Part of a sketch, scaled with one factor for both axes so the shape is not distorted.
private struct SketchLine: Shape {
    let path: PathSketch
    let from: Int
    let to: Int
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        let area = rect.insetBy(dx: inset, dy: inset)
        guard to > from, let minX = path.x.min(), let maxX = path.x.max(), let minY = path.y.min(), let maxY = path.y.max(),
              area.width > 0, area.height > 0 else { return Path() }
        let scale = min(area.width / CGFloat(max(maxX - minX, 1e-6)), area.height / CGFloat(max(maxY - minY, 1e-6)))
        func point(_ i: Int) -> CGPoint {
            CGPoint(x: area.midX + (CGFloat(path.x[i]) - CGFloat(minX + maxX) / 2) * scale,
                    y: area.midY - (CGFloat(path.y[i]) - CGFloat(minY + maxY) / 2) * scale)
        }
        return Path { p in
            p.move(to: point(from))
            for i in (from + 1)...to { p.addLine(to: point(i)) }
        }
    }
}
