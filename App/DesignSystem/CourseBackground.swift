import SwiftUI

/// A faint course map behind every page: a winding hole, bunkers, contours and trees. Stays still while the page scrolls.
struct CourseBackground: View {
    var body: some View {
        Canvas { context, size in
            let line = GraphicsContext.Shading.color(Palette.map)
            func stroke(_ path: Path, _ width: CGFloat = 1) { context.stroke(path, with: line, style: .init(lineWidth: width, lineJoin: .round)) }
            let w = size.width, h = size.height
            func edge(_ side: Double, _ phase: Double) -> Path {
                var path = Path()
                path.addLines(stride(from: -20.0, through: h + 20, by: 6).map { y in
                    let t = y / 120
                    let middle = w * 0.5 + 46 * sin(t * 0.8 + 0.6) + 14 * sin(t * 2.1)
                    return CGPoint(x: middle + side * (58 + 9 * sin(t * 2.7 + phase) + 4 * sin(t * 6.3 + phase)), y: y)
                })
                return path
            }
            func blob(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ seed: Double) -> Path {
                var path = Path()
                path.addLines((0...72).map { i in
                    let a = Double(i) / 72 * 2 * .pi, r = 1 + 0.16 * sin(3 * a + seed) + 0.09 * sin(5 * a + 2 * seed)
                    return CGPoint(x: x * w + rx * r * cos(a), y: y * h + ry * r * sin(a))
                })
                path.closeSubpath()
                return path
            }
            stroke(edge(-1, 0)); stroke(edge(1, 1.7))
            for (x, y, rx, ry, seed) in [(0.24, 0.16, 13.0, 34.0, 1.0), (0.79, 0.31, 12, 30, 2.4), (0.2, 0.55, 15, 24, 4.1), (0.82, 0.72, 13, 36, 0.4)] {
                stroke(blob(x, y, rx, ry, seed), 1.2)
            }
            for (i, r) in [26.0, 38, 52].enumerated() { stroke(blob(0.58, 0.07, r, r * 1.25, 0.8 + Double(i) * 0.1)) }
            for ring in 1...5 {
                let r = Double(ring) * 34
                stroke(blob(1.04, 0.5, r, r * 1.5, 1.3), 0.7)
                stroke(blob(-0.05, 0.86, r, r * 1.2, 3.2), 0.7)
                stroke(blob(-0.06, 0.33, r * 0.8, r * 1.1, 5), 0.7)
            }
            for (x, y) in [(0.86, 0.13), (0.92, 0.155), (0.84, 0.17), (0.9, 0.19), (0.1, 0.69), (0.15, 0.71), (0.08, 0.735), (0.93, 0.88), (0.88, 0.905)] {
                stroke(Path(ellipseIn: CGRect(x: x * w - 8, y: y * h - 8, width: 16, height: 16)))
            }
            for (yards, y) in [("150", 0.42), ("100", 0.24), ("200", 0.64)] {
                context.draw(Text("• \(yards)").font(.custom("DMMono-Regular", fixedSize: 9)).foregroundStyle(Palette.map), at: CGPoint(x: w * 0.5, y: y * h))
            }
        }
        .background(Palette.canvas)
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
