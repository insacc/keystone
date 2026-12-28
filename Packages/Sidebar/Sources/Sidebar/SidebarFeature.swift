import AppShell

/// Vertical tab sidebar: URL bar, favorites, pinned tabs with nested folders,
/// Today tabs, drag and drop, and the bottom bar.
@MainActor
public struct SidebarFeature: KeystoneFeature {
    public static let id = "sidebar"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        registry.sidebarContent.setContent { shell, session in SidebarContainerView(shell: shell, session: session) }
        registry.commands.register(Command(id: "sidebar.newFolder", title: "New Folder", keywords: ["group"],
                                           // ⌥⌘N is New Quick Window (Phase 11).
                                           shortcut: KeyboardShortcut("n", modifiers: [.command, .option, .shift]),
                                           menu: .file) { [weak registry] in
            guard let tabs = registry?.shell?.tabManager, let space = tabs.activeSpaceID else { return }
            Task { await SidebarActions(tabs: tabs).newFolder(in: space) }
        })
        registry.commands.register(Command(id: "sidebar.clearToday", title: "Clear Today Tabs",
                                           keywords: ["archive", "close all"]) { [weak registry] in
            guard let tabs = registry?.shell?.tabManager else { return }
            let ids = tabs.contents.today.map(\.item.id)
            Task { await SidebarActions(tabs: tabs).clearToday(ids) }
        })
    }
}
