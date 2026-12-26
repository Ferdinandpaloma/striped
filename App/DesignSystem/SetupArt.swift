import SwiftUI
import SwingCore

/// Line drawings for setup and calibration. The part to notice is persimmon.
struct SetupArt: View {
    enum Subject: Equatable {
        case phone(PhonePlacement, Handedness)
        case watch(WristSide, CrownSide)
        case headphones, address, tone, armSensor
    }

    let subject: Subject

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
        case .phone(.waistband, _): "Drawing: iPhone clipped to the front of a belt"
        case .phone(let placement, let hand):
            "Drawing: iPhone in the \((placement == .leadFrontPocket) == (hand == .right) ? "left" : "right") front pocket"
        case .watch(let wrist, let crown): "Drawing: watch on the \(wrist.rawValue) wrist with the Digital Crown on the \(crown.rawValue)"
        case .headphones: "Drawing: headphones in both ears, eyes on the ball"
        case .address: "Drawing: a golfer standing still at address"
        case .tone: "Drawing: sound coming from an iPhone"
        case .armSensor: "Drawing: a sensor strapped to the forearm"
        }
    }

    private func draw(in pen: Pen) {
        let body = Palette.neutralMark, accent = Palette.persimmon
        switch subject {
        case .phone(let placement, let hand):
            // From the front, the golfer's left is on the viewer's right.
            pen.roundedRect(CGRect(x: 64, y: 8, width: 72, height: 30), 10, stroke: body)
            pen.line([CGPoint(x: 62, y: 36), CGPoint(x: 138, y: 36)], Palette.ink, width: 6)
            pen.line([CGPoint(x: 66, y: 42), CGPoint(x: 60, y: 114), CGPoint(x: 92, y: 114), CGPoint(x: 100, y: 68),
                      CGPoint(x: 108, y: 114), CGPoint(x: 140, y: 114), CGPoint(x: 134, y: 42)], body, width: 3)
            pen.line([CGPoint(x: 72, y: 46), CGPoint(x: 88, y: 56)], body, width: 2)
            pen.line([CGPoint(x: 128, y: 46), CGPoint(x: 112, y: 56)], body, width: 2)
            let isRightSide = (placement == .leadFrontPocket) == (hand == .right)
            let phone = placement == .waistband ? CGRect(x: 90, y: 20, width: 20, height: 34)
                : CGRect(x: isRightSide ? 113 : 69, y: 50, width: 18, height: 32)
            pen.roundedRect(phone, 4, fill: accent)
            pen.roundedRect(phone.insetBy(dx: 2.5, dy: 3.5), 2, fill: Palette.card)
        case .watch(let wrist, let crown):
            // The arm comes in from its own side, as the wearer sees it.
            pen.line([CGPoint(x: 10, y: 40), CGPoint(x: 190, y: 40)], body, width: 3)
            pen.line([CGPoint(x: 10, y: 88), CGPoint(x: 190, y: 88)], body, width: 3)
            let hand = wrist == .left ? 182.0 : 18
            for y in [48.0, 58, 68, 78] {
                pen.line([CGPoint(x: hand - (wrist == .left ? 14 : -14), y: y), CGPoint(x: hand + (wrist == .left ? 10 : -10), y: y)], body, width: 7)
            }
            pen.roundedRect(CGRect(x: 82, y: 30, width: 36, height: 68), 6, fill: Palette.ink)
            pen.roundedRect(CGRect(x: 72, y: 38, width: 56, height: 52), 14, fill: Palette.card, stroke: Palette.ink, width: 4)
            pen.roundedRect(CGRect(x: crown == .right ? 130 : 62, y: 48, width: 8, height: 14), 3, fill: accent)
            pen.line([CGPoint(x: 84, y: 64), CGPoint(x: 106, y: 64)], Palette.backswing, width: 6)
            pen.line([CGPoint(x: 112, y: 64), CGPoint(x: 117, y: 64)], Palette.downswing, width: 6)
        case .headphones:
            pen.ring(CGPoint(x: 100, y: 46), 28, body, width: 4)
            for (x, direction) in [(70.0, -1.0), (130, 1)] {
                pen.dot(CGPoint(x: x, y: 46), 7, accent)
                pen.line([CGPoint(x: x + direction * 2, y: 50), CGPoint(x: x + direction * 2, y: 64)], accent, width: 5)
            }
            pen.dot(CGPoint(x: 91, y: 50), 3, Palette.ink)
            pen.dot(CGPoint(x: 109, y: 50), 3, Palette.ink)
            pen.line([CGPoint(x: 100, y: 80), CGPoint(x: 100, y: 98)], Palette.ink, width: 2, dash: [3, 5])
            pen.dot(CGPoint(x: 100, y: 108), 5, Palette.ink)
        case .address:
            pen.golfer()
            pen.dot(CGPoint(x: 111, y: 107), 5, accent)
            for x in [52.0, 148] {
                let inward = x < 100 ? 10.0 : -10
                pen.line([CGPoint(x: x + inward, y: 14), CGPoint(x: x, y: 14), CGPoint(x: x, y: 112), CGPoint(x: x + inward, y: 112)], accent, width: 3)
            }
        case .tone:
            pen.roundedRect(CGRect(x: 58, y: 18, width: 44, height: 84), 9, fill: Palette.card, stroke: Palette.ink, width: 4)
            for (radius, x) in [(16.0, 102.0), (30, 102), (44, 102)] {
                pen.arc(center: CGPoint(x: x, y: 60), radius: radius, from: -45, to: 45, accent, width: 5)
            }
        case .armSensor:
            pen.line([CGPoint(x: 10, y: 40), CGPoint(x: 150, y: 40)], body, width: 3)
            pen.line([CGPoint(x: 10, y: 88), CGPoint(x: 150, y: 88)], body, width: 3)
            for y in [48.0, 58, 68, 78] { pen.line([CGPoint(x: 156, y: y), CGPoint(x: 182, y: y)], body, width: 7) }
            pen.roundedRect(CGRect(x: 88, y: 32, width: 14, height: 64), 3, fill: Palette.ink)
            pen.roundedRect(CGRect(x: 78, y: 48, width: 34, height: 32), 8, fill: accent)
        }
    }
}

/// A numbered step with its drawing.
struct HowToStep: View {
    let number: Int
    let art: SetupArt.Subject
    let text: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            SetupArt(subject: art).frame(width: 116, height: 78).background(Palette.inset, in: .rect(cornerRadius: 10))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(number)").font(.figure).foregroundStyle(Palette.persimmon)
                Text(text).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
#Preview {
    ScrollView {
        ForEach([SetupArt.Subject.phone(.leadFrontPocket, .right), .phone(.waistband, .right), .watch(.left, .right), .watch(.right, .left),
                 .headphones, .address, .tone, .armSensor].indices, id: \.self) { i in
            let all: [SetupArt.Subject] = [.phone(.leadFrontPocket, .right), .phone(.waistband, .right), .watch(.left, .right), .watch(.right, .left),
                                           .headphones, .address, .tone, .armSensor]
            SetupArt(subject: all[i]).frame(height: 120)
        }
    }
}
#endif
