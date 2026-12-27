import SwiftUI
import SwingCore

/// Graphics that can show the typical tour range. Each remembers its own switch.
enum ProGraphic: String, CaseIterable {
    case hips, path, head
    var key: String { "pro." + rawValue }
    static func forgetAll() { for graphic in allCases { UserDefaults.standard.removeObject(forKey: graphic.key) } }
}

/// Turns the green overlay of one graphic on and off. The mark and the fill change, not only the color.
struct ProToggle: View {
    let graphic: ProGraphic
    @AppStorage private var isOn: Bool

    init(_ graphic: ProGraphic) {
        self.graphic = graphic
        _isOn = AppStorage(wrappedValue: false, graphic.key)
    }

    private var name: String {
        switch graphic { case .hips: "Hips"; case .path: "Hand path"; case .head: "Head" }
    }

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.subheadline).accessibilityHidden(true)
                Text("Pro").font(.custom("DMMono-Medium", size: 14, relativeTo: .subheadline))
            }
            .foregroundStyle(isOn ? Palette.card : Palette.good)
            .padding(.horizontal, 12).frame(minHeight: 32)
            .background(isOn ? Palette.good : .clear, in: .capsule)
            .overlay { Capsule().strokeBorder(Palette.good, lineWidth: 1.2) }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name): compare with typical pro range")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// What the overlay says in words, one line for each position.
struct ProNotes: View {
    struct Line: Identifiable {
        let position: String
        let text: String
        var id: String { position }
    }
    static let noData = "No pro data"
    let lines: [Line]
    var source: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(line.position).textCase(.uppercase).font(.label).foregroundStyle(Palette.inkSecondary).frame(minWidth: 62, alignment: .leading)
                    Text(line.text).font(.subheadline).foregroundStyle(line.text == Self.noData ? Palette.inkSecondary : Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if let source { Text(source).font(.caption).foregroundStyle(Palette.inkSecondary).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Rectangle().fill(Palette.good).frame(width: 2.5) }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension ProRange {
    /// Such as "12° less turn than the typical pro range".
    func comparison(turn degrees: Double) -> String {
        let excess = Int(excess(degrees.rounded()))
        return excess == 0 ? "Inside the typical pro range" : "\(abs(excess))° \(excess < 0 ? "less" : "more") turn than the typical pro range"
    }
}
