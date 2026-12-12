import AppKit
import BrowserCore

/// A context-menu entry a feature adds to sidebar rows (e.g. "Open in Split View").
public struct SidebarItemMenuItem {
    public var title: String
    public var action: @MainActor () -> Void

    public init(title: String, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.action = action
    }
}

/// Features contribute entries to the sidebar's context menu; whichever module
/// draws the sidebar adds them below its own.
@MainActor
public final class SidebarItemMenuRegistry {
    public typealias Provider = @MainActor (SidebarItem) -> [SidebarItemMenuItem]
    private var providers: [(id: String, make: Provider)] = []

    public init() {}

    public func register(_ id: String, _ provider: @escaping Provider) {
        providers.removeAll { $0.id == id }
        providers.append((id, provider))
    }

    public func unregister(_ id: String) {
        providers.removeAll { $0.id == id }
    }

    public func items(for item: SidebarItem) -> [SidebarItemMenuItem] {
        providers.flatMap { $0.make(item) }
    }
}

/// Dragging sidebar rows, for features that accept them elsewhere (Split View's page drop zones).
public enum SidebarDrag {
    /// Pasteboard type carrying the dragged item's id.
    public static let pasteboardType = NSPasteboard.PasteboardType("com.keystone.sidebar-item")
    /// Posted when a sidebar row drag starts / ends; `object` is the item id string.
    public static let began = Notification.Name("KeystoneSidebarDragBegan")
    public static let ended = Notification.Name("KeystoneSidebarDragEnded")
}
