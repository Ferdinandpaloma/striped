import SwiftUI
import SwingCore

/// A plain line drawing of what a drill trains. Drawn in code; not a picture of a real golfer.
struct DrillArt: View {
    enum Subject { case rhythm, takeaway, head, hips, sequence, path, putting }

    let subject: Subject

    init(_ drill: Drill) {
        subject = switch drill.metric {
        case _ where drill.strokes == [.putt]: .putting
        case .backswingDuration: .takeaway
        case let metric?:
            switch metric.group {
            case .tempo: .rhythm
            case .wrist: .path
            case .head: .head
            case .hip: .hips
            case .sequence: .sequence
            }
        case nil: .rhythm
        }
    }

    var body: some View {
        Canvas { context, size in
            // Drawn on a 200 × 120 grid.
            let scale = min(size.width / 200, size.height / 120)
            context.translateBy(x: (size.width - 200 * scale) / 2, y: (size.height - 120 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            draw(in: Pen(context: context))
        }
        .accessibilityElement()
        .accessibilityLabel(description)
        .accessibilityAddTraits(.isImage)
    }

    private var description: String {
        switch subject {
        case .rhythm: "Drawing: a long backswing arc and a short downswing arc with three beats"
        case .takeaway: "Drawing: the club moving back low to the ground"
        case .head: "Drawing: a golfer with the head held over the ball"
        case .hips: "Drawing: hips turning, seen from above"
        case .sequence: "Drawing: a step toward the target before the arms swing"
        case .path: "Drawing: the hands going back and through on one line"
        case .putting: "Drawing: a putting stroke of equal length back and through"
        }
    }

    private func draw(in pen: Pen) {
        switch subject {
        case .rhythm:
            pen.golfer()
            let centre = CGPoint(x: 100, y: 60)
            pen.arc(center: centre, radius: 46, from: 90, to: 250, Palette.backswing, width: 6)
            pen.arc(center: centre, radius: 35, from: 250, to: 90, Palette.downswing, width: 6, clockwise: true)
            for (step, name) in ["1", "2", "3"].enumerated() {
                pen.number(name, at: pen.point(centre, 62, 140 + Double(step) * 50), Palette.backswing)
            }
            pen.number("1", at: CGPoint(x: 134, y: 100), Palette.downswing)
        case .takeaway:
            pen.golfer()
            pen.line([CGPoint(x: 20, y: 112), CGPoint(x: 180, y: 112)], Palette.neutralMark, width: 2)
            pen.line([CGPoint(x: 116, y: 104), CGPoint(x: 80, y: 105), CGPoint(x: 52, y: 100), CGPoint(x: 34, y: 86)], Palette.backswing, width: 6)
            pen.arrowhead(at: CGPoint(x: 34, y: 86), angle: 225, Palette.backswing)
            pen.dot(CGPoint(x: 124, y: 106), 5, Palette.ink)
        case .head:
            pen.golfer(headColor: Palette.persimmon)
            pen.line([CGPoint(x: 100, y: 30), CGPoint(x: 100, y: 104)], Palette.persimmon, width: 2, dash: [3, 5])
            pen.ring(CGPoint(x: 100, y: 22), 17, Palette.persimmon, dash: [4, 4])
            pen.dot(CGPoint(x: 100, y: 108), 5, Palette.ink)
        case .hips:
            let centre = CGPoint(x: 100, y: 60)
            pen.ring(centre, 44, Palette.line, dash: [4, 5])
            pen.line([CGPoint(x: 62, y: 60), CGPoint(x: 138, y: 60)], Palette.neutralMark, width: 3, dash: [4, 6])
            pen.line([pen.point(centre, 38, 225), pen.point(centre, 38, 45)], Palette.ink, width: 16)
            pen.arc(center: centre, radius: 52, from: 0, to: 45, Palette.backswing, width: 5)
            pen.arc(center: centre, radius: 52, from: 180, to: 225, Palette.backswing, width: 5)
            pen.arrowhead(at: pen.point(centre, 52, 45), angle: 135, Palette.backswing)
            pen.arrowhead(at: pen.point(centre, 52, 225), angle: 315, Palette.backswing)
        case .sequence:
            pen.golfer()
            pen.line([CGPoint(x: 118, y: 112), CGPoint(x: 160, y: 112)], Palette.persimmon, width: 6)
            pen.arrowhead(at: CGPoint(x: 160, y: 112), angle: 0, Palette.persimmon)
            pen.arc(center: CGPoint(x: 100, y: 60), radius: 46, from: 180, to: 250, Palette.backswing, width: 6)
            pen.number("1", at: CGPoint(x: 172, y: 100), Palette.persimmon)
            pen.number("2", at: CGPoint(x: 34, y: 34), Palette.backswing)
        case .path:
            pen.line([CGPoint(x: 24, y: 106), CGPoint(x: 176, y: 106)], Palette.neutralMark, width: 4)
            pen.arc(center: CGPoint(x: 100, y: 34), radius: 58, from: 160, to: 20, Palette.backswing, width: 10, clockwise: true)
            pen.arc(center: CGPoint(x: 100, y: 34), radius: 58, from: 160, to: 20, Palette.downswing, width: 3, clockwise: true)
            pen.arrowhead(at: pen.point(CGPoint(x: 100, y: 34), 58, 20), angle: 290, Palette.downswing)
            pen.dot(CGPoint(x: 100, y: 92), 5, Palette.ink)
        case .putting:
            pen.line([CGPoint(x: 20, y: 86), CGPoint(x: 180, y: 86)], Palette.neutralMark, width: 2)
            pen.line([CGPoint(x: 94, y: 62), CGPoint(x: 40, y: 62)], Palette.backswing, width: 7)
            pen.arrowhead(at: CGPoint(x: 40, y: 62), angle: 180, Palette.backswing)
            pen.line([CGPoint(x: 106, y: 62), CGPoint(x: 160, y: 62)], Palette.downswing, width: 7)
            pen.arrowhead(at: CGPoint(x: 160, y: 62), angle: 0, Palette.downswing)
            pen.dot(CGPoint(x: 100, y: 79), 6, Palette.ink)
            for x in [28.0, 172] { pen.line([CGPoint(x: x, y: 78), CGPoint(x: x, y: 86)], Palette.ink, width: 3) }
        }
    }
}

/// Small drawing helpers shared by the app's line drawings. Angles are in degrees, 0 to the right and growing clockwise on screen.
struct Pen {
    let context: GraphicsContext

    func point(_ center: CGPoint, _ radius: Double, _ degrees: Double) -> CGPoint {
        CGPoint(x: center.x + radius * cos(degrees * .pi / 180), y: center.y + radius * sin(degrees * .pi / 180))
    }
    func line(_ points: [CGPoint], _ color: Color, width: Double, dash: [CGFloat] = []) {
        var path = Path(); path.addLines(points)
        context.stroke(path, with: .color(color), style: .init(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash))
    }
    func arc(center: CGPoint, radius: Double, from: Double, to: Double, _ color: Color, width: Double, clockwise: Bool = false) {
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: clockwise)
        context.stroke(path, with: .color(color), style: .init(lineWidth: width, lineCap: .round))
    }
    func dot(_ center: CGPoint, _ radius: Double, _ color: Color) {
        context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)), with: .color(color))
    }
    func ring(_ center: CGPoint, _ radius: Double, _ color: Color, dash: [CGFloat] = [], width: Double = 2) {
        context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)),
                       with: .color(color), style: .init(lineWidth: width, dash: dash))
    }
    func arrowhead(at tip: CGPoint, angle: Double, _ color: Color, size: Double = 12) {
        var path = Path()
        path.addLines([point(tip, size * 0.7, angle), point(tip, size * 0.7, angle + 130), point(tip, size * 0.7, angle - 130)])
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }
    func number(_ text: String, at center: CGPoint, _ color: Color) {
        context.draw(Text(text).font(.system(size: 18, weight: .bold).width(.condensed)).foregroundStyle(color), at: center)
    }
    func roundedRect(_ rect: CGRect, _ radius: Double, fill: Color? = nil, stroke: Color? = nil, width: Double = 3) {
        let path = Path(roundedRect: rect, cornerRadius: radius)
        if let fill { context.fill(path, with: .color(fill)) }
        if let stroke { context.stroke(path, with: .color(stroke), lineWidth: width) }
    }
    /// Face-on golfer at address, centred at x = 100 with feet at y = 112.
    func golfer(headColor: Color = Palette.neutralMark) {
        let body = Palette.neutralMark
        dot(CGPoint(x: 100, y: 22), 10, headColor)
        line([CGPoint(x: 86, y: 40), CGPoint(x: 114, y: 40)], body, width: 5)
        line([CGPoint(x: 100, y: 40), CGPoint(x: 100, y: 70)], body, width: 5)
        line([CGPoint(x: 84, y: 112), CGPoint(x: 91, y: 70), CGPoint(x: 109, y: 70), CGPoint(x: 116, y: 112)], body, width: 5)
        line([CGPoint(x: 86, y: 40), CGPoint(x: 100, y: 68), CGPoint(x: 114, y: 40)], body, width: 4)
        line([CGPoint(x: 100, y: 68), CGPoint(x: 103, y: 106)], Palette.ink, width: 2.5)
    }
}
