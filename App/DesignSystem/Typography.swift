import SwiftUI

/// Serif headings and typewriter figures over standard body text, like a yardage book. All sizes follow Dynamic Type.
extension Font {
    static let screenHeading = Font.system(.title2, design: .serif, weight: .semibold).italic()
    static let cardHeading = Font.system(.headline, design: .serif, weight: .semibold)
    static let figure = Font.system(.title3, design: .monospaced, weight: .semibold)
    static let figureLarge = Font.system(.largeTitle, design: .serif, weight: .semibold)
    /// Column names and other small labels.
    static let label = Font.system(.caption, design: .monospaced, weight: .medium)
    static let aside = Font.system(.subheadline, design: .serif).italic()
}

enum Spacing {
    static let tight: CGFloat = 6
    static let small: CGFloat = 10
    static let card: CGFloat = 16
    static let section: CGFloat = 28
}
