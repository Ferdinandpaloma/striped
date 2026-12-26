import SwiftUI
import UIKit

/// Slate and persimmon: overcast range light, and the wood clubmakers once shaped by hand.
/// Backswing is always blue and downswing always persimmon, on every screen.
enum Palette {
    static let canvas = dynamic(0xEBEFF3, 0x0D141B)
    static let card = dynamic(0xFFFFFF, 0x18212B)
    static let inset = dynamic(0xF0F3F6, 0x222E3A)
    static let line = dynamic(0xD3DBE2, 0x33414F)

    static let ink = dynamic(0x14202B, 0xF1F5F8)
    static let inkSecondary = dynamic(0x4C5C6B, 0xA9B7C4)

    /// Interactive tint; also readable as text on `card` and `canvas`.
    static let persimmon = dynamic(0xBF3F17, 0xF27A4E)
    static let onPersimmon = dynamic(0xFFFFFF, 0x1D0D06)

    // Chart marks, validated for colour-vision deficiency on `card`.
    static let backswing = dynamic(0x2A6DB0, 0x4F94DB)
    static let downswing = dynamic(0xC8431A, 0xEB6A3C)
    static let comparison = dynamic(0x0E8A78, 0x2BA38F)
    static let neutralMark = dynamic(0x8595A3, 0x667888)

    // State. Always paired with a symbol and words.
    static let good = dynamic(0x1B5C31, 0x63C784)
    static let caution = dynamic(0x6E4700, 0xE8B34A)
    static let bad = dynamic(0xA8201A, 0xFF8F87)

    // Fixed-dark hero surface used by the live screen and Live Activity in both appearances.
    static let slate = Color(uiColor: UIColor(hex: 0x16212C))
    static let slateRaised = Color(uiColor: UIColor(hex: 0x263442))
    static let onSlate = Color(uiColor: UIColor(hex: 0xF1F5F8))
    static let onSlateSecondary = Color(uiColor: UIColor(hex: 0xAFBDC9))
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
