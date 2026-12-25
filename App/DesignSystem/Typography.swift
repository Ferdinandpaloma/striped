import SwiftUI

/// Condensed, scoreboard-like figures and headings over standard body text. All sizes follow Dynamic Type.
extension Font {
    static let screenHeading = Font.title2.weight(.bold).width(.condensed)
    static let cardHeading = Font.headline.width(.condensed)
    static let figure = Font.title2.weight(.semibold).width(.condensed)
    static let figureLarge = Font.largeTitle.weight(.bold).width(.condensed)
}

enum Spacing {
    static let tight: CGFloat = 6
    static let small: CGFloat = 10
    static let card: CGFloat = 16
    static let section: CGFloat = 28
}
