import CoreGraphics

/// Where and how big the command bar is drawn.
enum CommandBarLayout: Equatable {
    /// ⌘T / ⌘L: centred in the window (the original look).
    case centered
    /// Dropped down from the sidebar URL bar, like Arc: the card covers the bar.
    case anchored(cardWidth: CGFloat, maxHeight: CGFloat)

    /// Preferred card width when anchored; shrinks to fit the window.
    static let anchoredWidth: CGFloat = 460
    /// Transparent room around the card in the panel, for its shadow.
    static let horizontalMargin: CGFloat = 24
    static let topMargin: CGFloat = 12
    static let bottomMargin: CGFloat = 28
    /// Gap kept between the card and the window's right and bottom edges.
    static let windowGap: CGFloat = 8
    /// Least room below the URL bar for the card to drop down; less opens it centred.
    static let minimumAnchoredHeight: CGFloat = 120

    var fieldHeight: CGFloat { self == .centered ? 52 : 40 }
    var fieldFontSize: CGFloat { self == .centered ? 18 : 14 }
}
