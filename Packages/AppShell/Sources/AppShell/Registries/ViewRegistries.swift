import SwiftUI

/// A pane of the Settings window.
@MainActor
public struct SettingsPane: Identifiable {
    public let id: String
    public var title: String
    /// SF Symbol.
    public var icon: String
    /// Lower comes first.
    public var order: Int
    public var makeView: @MainActor () -> AnyView

    public init<Content: View>(id: String, title: String, icon: String, order: Int = 100,
                               @ViewBuilder content: @escaping @MainActor () -> Content) {
        self.id = id
        self.title = title
        self.icon = icon
        self.order = order
        makeView = { AnyView(content()) }
    }
}

@MainActor
public final class SettingsPaneRegistry {
    public private(set) var panes: [SettingsPane] = []

    public init() {}

    /// Adds or replaces (same id) a pane.
    public func register(_ pane: SettingsPane) {
        panes.removeAll { $0.id == pane.id }
        panes.append(pane)
        panes.sort { ($0.order, $0.title) < ($1.order, $1.title) }
    }
}

/// Something a module adds to the sidebar.
@MainActor
public struct SidebarSection: Identifiable {
    public enum Placement: Sendable {
        /// Above the tabs (e.g. favorites grid).
        case top
        /// Below the tabs.
        case bottom
        /// A small button in the bottom bar (e.g. archive, downloads).
        case bottomBar
    }

    public let id: String
    public var placement: Placement
    public var order: Int
    public var makeView: @MainActor () -> AnyView

    public init<Content: View>(id: String, placement: Placement, order: Int = 100,
                               @ViewBuilder content: @escaping @MainActor () -> Content) {
        self.id = id
        self.placement = placement
        self.order = order
        makeView = { AnyView(content()) }
    }
}

@MainActor
@Observable
public final class SidebarSectionRegistry {
    public private(set) var sections: [SidebarSection] = []

    public init() {}

    public func register(_ section: SidebarSection) {
        sections.removeAll { $0.id == section.id }
        sections.append(section)
        sections.sort { $0.order < $1.order }
    }

    public func unregister(_ id: String) {
        sections.removeAll { $0.id == id }
    }

    public func sections(in placement: SidebarSection.Placement) -> [SidebarSection] {
        sections.filter { $0.placement == placement }
    }
}

/// A small control inside the URL bar (site controls, shield count, ...).
/// The view should be about 20pt tall; it sits on the URL bar's background.
@MainActor
public struct URLBarAccessory: Identifiable {
    public enum Placement: Sendable {
        /// Left of the address (e.g. the site controls button).
        case leading
        /// Right of the address (e.g. the blocked-content shield).
        case trailing
    }

    public let id: String
    public var placement: Placement
    public var order: Int
    public var makeView: @MainActor () -> AnyView

    public init<Content: View>(id: String, placement: Placement, order: Int = 100,
                               @ViewBuilder content: @escaping @MainActor () -> Content) {
        self.id = id
        self.placement = placement
        self.order = order
        makeView = { AnyView(content()) }
    }
}

@MainActor
@Observable
public final class URLBarAccessoryRegistry {
    public private(set) var accessories: [URLBarAccessory] = []

    public init() {}

    public func register(_ accessory: URLBarAccessory) {
        accessories.removeAll { $0.id == accessory.id }
        accessories.append(accessory)
        accessories.sort { $0.order < $1.order }
    }

    public func unregister(_ id: String) {
        accessories.removeAll { $0.id == id }
    }

    public func accessories(in placement: URLBarAccessory.Placement) -> [URLBarAccessory] {
        accessories.filter { $0.placement == placement }
    }
}
