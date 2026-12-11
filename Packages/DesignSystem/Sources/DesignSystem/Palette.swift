import AppKit

/// Semantic colours. Phase 13 (Themes) makes these follow the active space's theme.
@MainActor
public enum Palette {
    /// Fill behind the web content area.
    public static var contentBackground: NSColor { .textBackgroundColor }
    /// Hairline between sidebar and content.
    public static var separator: NSColor { .separatorColor }
}
