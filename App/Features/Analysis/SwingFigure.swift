import SwiftUI
import SwingCore

/// Two schematic views driven by the playhead: hand arc from the front, head and hip turn from above.
struct SwingFigure: View {
    let motion: SwingMotion
    let playhead: Playhead
    let handedness: Handedness

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                if !motion.hands.isEmpty { panel("From the front", front) }
                if !motion.hip.isEmpty || !motion.headYaw.isEmpty { panel("From above", above) }
            }
            Text(caption).font(.caption).foregroundStyle(Palette.inkSecondary)
        }
    }

    private func panel(_ title: String, _ drawing: some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
            drawing.aspectRatio(1, contentMode: .fit).background(Palette.inset, in: .rect(cornerRadius: 10))
        }
        .frame(maxWidth: 220)
    }

    private var caption: String {
        var parts = ["Estimated drawing, not video."]
        if !motion.hands.isEmpty { parts.append("The hand arc assumes a straight arm and comes from the angle of your watch.") }
        if motion.hip.isEmpty { parts.append("Hip turn is missing because your iPhone sent no motion.") }
        if motion.headYaw.isEmpty { parts.append("Head turn is missing because your headphones sent no motion.") }
        return parts.joined(separator: " ")
    }

    private var front: some View {
        Canvas { context, size in
            let s = size.width
            let shoulder = CGPoint(x: s * 0.5, y: s * 0.45)
            let reach = s * 0.38
            func place(_ p: HandPoint) -> CGPoint { CGPoint(x: shoulder.x + p.x * reach, y: shoulder.y - p.y * reach) }

            var body = Path()
            body.addEllipse(in: CGRect(x: s * 0.44, y: s * 0.2, width: s * 0.12, height: s * 0.15))
            body.move(to: CGPoint(x: s * 0.5, y: s * 0.38)); body.addLine(to: CGPoint(x: s * 0.5, y: s * 0.62))
            body.move(to: CGPoint(x: s * 0.41, y: s * 0.41)); body.addLine(to: CGPoint(x: s * 0.59, y: s * 0.41))
            body.move(to: CGPoint(x: s * 0.5, y: s * 0.62)); body.addLine(to: CGPoint(x: s * 0.4, y: s * 0.93))
            body.move(to: CGPoint(x: s * 0.5, y: s * 0.62)); body.addLine(to: CGPoint(x: s * 0.6, y: s * 0.93))
            context.stroke(body, with: .color(Palette.neutralMark.opacity(0.7)), style: .init(lineWidth: 3, lineCap: .round))

            let top = motion.relative(.top), impact = motion.relative(.impact)
            // Wider underneath, so both stay visible where they overlap.
            for (range, color, width) in [(0.0...max(0, top), Palette.backswing, 9.0), (top...max(top, impact), Palette.downswing, 3.0)] {
                var path = Path()
                path.addLines(motion.hands.filter { range.contains($0.time) }.map(place))
                context.stroke(path, with: .color(color), style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            if let now = motion.hands.min(by: { abs($0.time - playhead.time) < abs($1.time - playhead.time) }) {
                var arm = Path(); arm.move(to: shoulder); arm.addLine(to: place(now))
                context.stroke(arm, with: .color(Palette.ink), style: .init(lineWidth: 4, lineCap: .round))
                let p = place(now)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)), with: .color(Palette.downswing))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Estimated hand arc from the front, blue for backswing and orange for downswing")
    }

    private var above: some View {
        let hip = motion.hip.value(at: playhead.time)
        let head = motion.headYaw.value(at: playhead.time)
        return Canvas { context, size in
            let s = size.width, centre = CGPoint(x: s / 2, y: s / 2)
            // Viewed from above with the golfer facing the bottom of the panel, their left is on the right,
            // and a counter-clockwise turn about the vertical is counter-clockwise on screen.
            func bar(_ degrees: Double, _ half: Double, _ width: Double, _ color: Color, dashed: Bool = false) {
                let a = -degrees * .pi / 180
                var path = Path()
                path.move(to: CGPoint(x: centre.x - cos(a) * half, y: centre.y - sin(a) * half))
                path.addLine(to: CGPoint(x: centre.x + cos(a) * half, y: centre.y + sin(a) * half))
                context.stroke(path, with: .color(color), style: .init(lineWidth: width, lineCap: .round, dash: dashed ? [3, 6] : []))
            }
            if let hip {
                bar(0, s * 0.38, 2, Palette.neutralMark, dashed: true)
                bar(-hip * handedness.mirror, s * 0.36, s * 0.075, Palette.ink)
            }
            if let head {
                let r = s * 0.12
                context.fill(Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r)), with: .color(Palette.comparison))
                let a = (90 - head) * .pi / 180
                var nose = Path(); nose.move(to: centre)
                nose.addLine(to: CGPoint(x: centre.x + cos(a) * r * 1.5, y: centre.y + sin(a) * r * 1.5))
                context.stroke(nose, with: .color(Palette.comparison), style: .init(lineWidth: 5, lineCap: .round))
            }
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 2) {
                if let hip { LegendItem(color: Palette.ink, text: String(format: "Hips %.0f°", abs(hip))) }
                if let head { LegendItem(color: Palette.comparison, text: String(format: "Head %.0f°", abs(head))) }
            }
            .font(.caption).monospacedDigit().foregroundStyle(Palette.ink).padding(8)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .accessibilityElement()
        .accessibilityLabel("Estimated turn from above")
        .accessibilityValue([hip.map { String(format: "hips %.0f degrees", abs($0)) }, head.map { String(format: "head %.0f degrees", abs($0)) }]
            .compactMap { $0 }.joined(separator: ", "))
    }
}
