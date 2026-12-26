import SwiftUI
import UIKit

/// Ink on paper, like a yardage book. Backswing is always blue and downswing always rust, on every screen.
enum Palette {
    static let canvas = dynamic(0xF2F0E3, 0x14130F)
    static let card = dynamic(0xEBE4D4, 0x221F19)
    static let inset = dynamic(0xF3F0E4, 0x2D2A22)
    static let line = dynamic(0xD9D1BF, 0x474135)

    /// Lines of the course map behind a page.
    static let map = dynamic(0xE3E0D1, 0x211F19)
    /// Feet in drawings.
    static let shade = dynamic(0xD8D1C1, 0x39342A)

    static let ink = dynamic(0x11110F, 0xF4F0E3)
    static let inkSecondary = dynamic(0x59564C, 0xBDB6A5)

    /// Interactive tint; also readable as text on `card` and `canvas`.
    static let accent = dynamic(0x11110F, 0xF4F0E3)
    static let onAccent = dynamic(0xF3F0E4, 0x14130F)

    // Chart marks, validated for colour-vision deficiency on `card`.
    static let backswing = dynamic(0x1C4FA3, 0x5C94DC)
    static let downswing = dynamic(0xB7561A, 0xE0793A)
    static let comparison = dynamic(0x0E8A78, 0x2BA38F)
    static let neutralMark = dynamic(0x938E80, 0x7F7868)

    // State. Always paired with a symbol and words.
    static let good = dynamic(0x17613A, 0x63C784)
    static let caution = dynamic(0x6E4700, 0xE8B34A)
    static let bad = dynamic(0xA8201A, 0xFF8F87)

    // Fixed-dark hero surface used by the live screen and Live Activity in both appearances.
    static let slate = Color(uiColor: UIColor(hex: 0x2A241B))
    static let slateRaised = Color(uiColor: UIColor(hex: 0x3E3629))
    static let onSlate = Color(uiColor: UIColor(hex: 0xF7F2E6))
    static let onSlateSecondary = Color(uiColor: UIColor(hex: 0xCBC0AA))
    static let slateBackswing = Color(uiColor: UIColor(hex: 0x5BA0E6))
    static let slateDownswing = Color(uiColor: UIColor(hex: 0xF27A4E))
    static let slateGood = Color(uiColor: UIColor(hex: 0x6FD391))
    static let slateCaution = Color(uiColor: UIColor(hex: 0xF0BD58))

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    fileprivate convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// The app's signature: one swing drawn as its two time spans, to scale.
struct TempoBar: View {
    let backswing: Double
    let downswing: Double
    var height: CGFloat = 10
    var backswingColor = Palette.backswing
    var downswingColor = Palette.downswing

    var body: some View {
        GeometryReader { proxy in
            let total = max(backswing + downswing, 0.001)
            let gap: CGFloat = 3
            HStack(spacing: gap) {
                UnevenRoundedRectangle(topLeadingRadius: height / 2, bottomLeadingRadius: height / 2)
                    .fill(backswingColor)
                    .frame(width: max(0, (proxy.size.width - gap) * backswing / total))
                UnevenRoundedRectangle(bottomTrailingRadius: height / 2, topTrailingRadius: height / 2)
                    .fill(downswingColor)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
