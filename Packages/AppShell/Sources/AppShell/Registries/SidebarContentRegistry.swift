import AppKit

/// Lets the Sidebar feature supply the whole sidebar view (the window falls
/// back to a plain built-in list when nothing is registered).
@MainActor
public final class SidebarContentRegistry {
    public private(set) var makeContent: (@MainActor (Shell, WindowSession) -> NSView)?

    public init() {}

    /// Registers the sidebar's content. The view is created once per window
    /// and moves between the window and the hover-reveal panel. It draws the given
    /// session's space and selection, not the focused window's.
    public func setContent(_ make: @escaping @MainActor (Shell, WindowSession) -> NSView) {
        makeContent = make
    }
}
