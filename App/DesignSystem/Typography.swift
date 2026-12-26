import CoreText
import SwiftUI
import UIKit

/// Fraunces for headings, DM Mono for figures and labels, the system font for reading. All sizes follow Dynamic Type.
/// Both fonts are under the SIL Open Font License; see App/Fonts.
extension Font {
    static let screenHeading = custom("Fraunces-SemiBoldItalic", size: 23, relativeTo: .title2)
    static let cardHeading = custom("Fraunces-SemiBold", size: 18, relativeTo: .headline)
    static let figure = custom("DMMono-Medium", size: 17, relativeTo: .title3)
    static let figureLarge = custom("Fraunces-SemiBold", size: 34, relativeTo: .largeTitle)
    static let numeral = custom("Fraunces-LightItalic", size: 50, relativeTo: .largeTitle)
    static let mono = custom("DMMono-Regular", size: 15, relativeTo: .subheadline)
    /// Column names and other small labels.
    static let label = custom("DMMono-Regular", size: 12, relativeTo: .caption)
    /// Units and qualifiers beside a figure.
    static let unit = custom("DMMono-Regular", size: 10.5, relativeTo: .caption2)
    static let aside = custom("Fraunces-Italic", size: 15, relativeTo: .subheadline)
    static func display(_ size: CGFloat) -> Font { custom("Fraunces-SemiBold", fixedSize: size) }
}

@MainActor enum Typography {
    /// Call once, before the first view appears.
    static func register() {
        for name in ["Fraunces", "Fraunces-Italic", "DMMono-Regular", "DMMono-Medium"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { assertionFailure("Missing font \(name)"); continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        func font(_ name: String, _ size: CGFloat, _ style: UIFont.TextStyle) -> UIFont {
            UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont(name: name, size: size) ?? .preferredFont(forTextStyle: style))
        }
        let bar = UINavigationBar.appearance(), ink = UIColor(Palette.ink)
        bar.largeTitleTextAttributes = [.font: font("Fraunces-SemiBoldItalic", 34, .largeTitle), .foregroundColor: ink]
        bar.titleTextAttributes = [.font: font("DMMono-Regular", 15, .headline), .foregroundColor: ink]
    }
}

enum Spacing {
    static let tight: CGFloat = 6
    static let small: CGFloat = 10
    static let card: CGFloat = 18
    static let section: CGFloat = 26
}
