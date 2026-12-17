import CoreGraphics

/// Layout constants shared by every module.
public enum Metrics {
    /// Default width of the sidebar.
    public static let sidebarWidth: CGFloat = 240
    /// Width of the sidebar while the Library is open.
    public static let libraryWidth: CGFloat = 420
    /// Narrowest the open Library gets; still fits the smallest window beside the page.
    public static let libraryMinimumWidth: CGFloat = 320
    /// Width of the Library's section rail.
    public static let libraryRailWidth: CGFloat = 84
    /// Smallest size the main window may be resized to.
    public static let minimumWindowSize = CGSize(width: 640, height: 420)
    /// Size of a fresh main window.
    public static let defaultWindowSize = CGSize(width: 1280, height: 820)
}
