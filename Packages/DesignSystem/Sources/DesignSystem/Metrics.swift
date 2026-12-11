import CoreGraphics

/// Layout constants shared by every module.
public enum Metrics {
    /// Default width of the sidebar.
    public static let sidebarWidth: CGFloat = 240
    /// Smallest size the main window may be resized to.
    public static let minimumWindowSize = CGSize(width: 640, height: 420)
    /// Size of a fresh main window.
    public static let defaultWindowSize = CGSize(width: 1280, height: 820)
}
