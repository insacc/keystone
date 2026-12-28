import SwiftUI

/// The Settings window's tabs, in Arc's order.
public enum SettingsTab: String, CaseIterable, Sendable {
    case general, profiles, links, shortcuts, advanced

    public var title: String {
        switch self {
        case .general: "General"
        case .profiles: "Profiles"
        case .links: "Links"
        case .shortcuts: "Shortcuts"
        case .advanced: "Advanced"
        }
    }

    /// SF Symbol for the toolbar tab.
    public var icon: String {
        switch self {
        case .general: "gearshape"
        case .profiles: "person.2"
        case .links: "link"
        case .shortcuts: "command"
        case .advanced: "gearshape.2"
        }
    }
}

/// One card in a Settings tab. Its content is the card's rows: no `Form` or `Section`
/// around them, and lifecycle modifiers on a single row (on several they run once per row).
@MainActor
public struct SettingsSection: Identifiable {
    public let id: String
    public var tab: SettingsTab
    /// Card header; nil draws the card without one (e.g. the default-browser callout).
    public var title: String?
    /// SF Symbol shown in the header.
    public var icon: String?
    /// Lower comes first within the tab.
    public var order: Int
    public var footer: String?
    public var makeView: @MainActor () -> AnyView

    public init<Content: View>(id: String, tab: SettingsTab, title: String? = nil, icon: String? = nil,
                               order: Int = 100, footer: String? = nil,
                               @ViewBuilder content: @escaping @MainActor () -> Content) {
        self.id = id
        self.tab = tab
        self.title = title
        self.icon = icon
        self.order = order
        self.footer = footer
        makeView = { AnyView(content()) }
    }
}

@MainActor
public final class SettingsPaneRegistry {
    public private(set) var sections: [SettingsSection] = []

    public init() {}

    /// Adds, or replaces a section with the same id. Keeps `sections` sorted by
    /// (tab's position in `SettingsTab.allCases`, order, title ?? id).
    public func register(_ section: SettingsSection) {
        sections.removeAll { $0.id == section.id }
        sections.append(section)
        sections = SettingsTab.allCases.flatMap { tab in
            sections(in: tab).sorted { ($0.order, $0.title ?? $0.id) < ($1.order, $1.title ?? $1.id) }
        }
    }

    /// The tab's sections, in order.
    public func sections(in tab: SettingsTab) -> [SettingsSection] {
        sections.filter { $0.tab == tab }
    }

    /// Tabs that have at least one section, in `allCases` order.
    public var tabs: [SettingsTab] {
        SettingsTab.allCases.filter { tab in sections.contains { $0.tab == tab } }
    }

    /// The tab for an id: a tab's rawValue first, then a section id; nil if neither.
    public func tab(for id: String) -> SettingsTab? {
        SettingsTab(rawValue: id) ?? sections.first { $0.id == id }?.tab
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
