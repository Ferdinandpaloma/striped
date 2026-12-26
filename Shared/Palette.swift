import SwiftUI
import UIKit

/// Paper and persimmon: a pencilled yardage book, and the wood clubmakers once shaped by hand.
/// Backswing is always blue and downswing always persimmon, on every screen.
enum Palette {
    static let canvas = dynamic(0xF5F1E8, 0x14120E)
    static let card = dynamic(0xEAE4D6, 0x211E18)
    static let inset = dynamic(0xF7F4EC, 0x2D2921)
    static let line = dynamic(0xD2C9B6, 0x474134)

    static let ink = dynamic(0x1C1A15, 0xF5F0E4)
    static let inkSecondary = dynamic(0x59523F, 0xBDB39F)

    /// Interactive tint; also readable as text on `card` and `canvas`.
    static let persimmon = dynamic(0xA63610, 0xF27A4E)
    static let onPersimmon = dynamic(0xFFFFFF, 0x1D0D06)

    // Chart marks, validated for colour-vision deficiency on `card`.
    static let backswing = dynamic(0x24579F, 0x5B9AE0)
    static let downswing = dynamic(0xC8431A, 0xEB6A3C)
    static let comparison = dynamic(0x0E8A78, 0x2BA38F)
    static let neutralMark = dynamic(0x958B77, 0x7D7462)

    // State. Always paired with a symbol and words.
    static let good = dynamic(0x1B5C31, 0x63C784)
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
