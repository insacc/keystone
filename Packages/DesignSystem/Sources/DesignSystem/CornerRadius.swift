import QuartzCore
import SwiftUI

/// The corner radii every surface in Keystone draws with. Choose by what the surface is,
/// never by a number. Always round with the continuous curve (the helpers below do).
public enum CornerRadius {
    /// No rounding: the content clips itself (command bar, Peek backdrop).
    public static let none: CGFloat = 0
    /// Favicons, artwork and other small images (16–24 pt).
    public static let image: CGFloat = 4
    /// Icon buttons, small controls, attached images, selection inside previews.
    public static let control: CGFloat = 6
    /// Sidebar rows, tiles, cards inside the sidebar, text fields, previews, small toolbars.
    public static let row: CGFloat = 8
    /// Page cards, popovers, drop targets and the picture-in-picture window.
    public static let card: CGFloat = 10
    /// Large floating surfaces: the command bar, Peek, default overlays.
    public static let panel: CGFloat = 12

    /// A fully rounded pill of `height`.
    public static func capsule(height: CGFloat) -> CGFloat { height / 2 }
}

public extension RoundedRectangle {
    /// A rounded rectangle on the shared continuous curve.
    static func continuous(_ radius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}

public extension CALayer {
    /// Rounds the layer on the shared continuous curve.
    func applyCornerRadius(_ radius: CGFloat) {
        cornerRadius = radius
        cornerCurve = .continuous
    }
}
