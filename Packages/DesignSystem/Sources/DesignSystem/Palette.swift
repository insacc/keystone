import AppKit

/// Semantic colours. The chrome's colours follow the active space's theme
/// (Phase 13): Theming sets `current`, and views listen for `didChange`.
@MainActor
public enum Palette {
    /// Fill behind the web content area.
    public static var contentBackground: NSColor { .textBackgroundColor }
    /// Hairline between sidebar and content.
    public static var separator: NSColor { .separatorColor }

    /// Posted when `current` changes. userInfo["animated"] is a Bool: cross-fade
    /// (a space switch) or follow at once (a swipe in progress).
    public static let didChange = Notification.Name("com.keystone.palette-did-change")

    /// The active space's palette.
    public private(set) static var current = ThemePalette.system
    /// Whether a theme is applied (false: system look).
    public private(set) static var isThemed = false
    /// Each space's accent, by space id (space switcher dots, icons).
    public static var spaceAccents: [String: RGBAColor] = [:]

    /// The accent for UI tinted by the theme (command bar, focus rings).
    public static var accent: NSColor { isThemed ? current.accent.nsColor : .controlAccentColor }

    public static func apply(_ palette: ThemePalette, themed: Bool = true, animated: Bool) {
        guard palette != current || themed != isThemed else { return }
        current = palette
        isThemed = themed
        NotificationCenter.default.post(name: didChange, object: nil, userInfo: ["animated": animated])
    }
}
