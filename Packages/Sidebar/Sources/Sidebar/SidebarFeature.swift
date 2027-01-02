import AppShell

/// Vertical tab sidebar: URL bar, favorites, pinned tabs with nested folders,
/// Today tabs, drag and drop, and the bottom bar.
@MainActor
public struct SidebarFeature: KeystoneFeature {
    public static let id = "sidebar"
    static let newLiveFolderCommandID = "sidebar.newLiveFolder"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        // Live folders fetch and save on their own schedule: not in an incognito session.
        let isIncognito = registry.shell?.isIncognito == true
        let liveFolders = isIncognito ? nil : registry.shell.map(makeLiveFolders)
        if let liveFolders { registry.keepAlive(liveFolders) }
        registry.sidebarContent.setContent { [weak liveFolders] shell, session in
            SidebarContainerView(shell: shell, session: session, liveFolders: liveFolders)
        }
        if !isIncognito {
            registry.commands.register(Command(id: Self.newLiveFolderCommandID, title: LiveFolderText.newLiveFolder,
                                               keywords: ["rss", "atom", "feed", "github", "pull requests"],
                                               menu: .file) { [weak liveFolders] in
                liveFolders?.showNewFolderSheet()
            })
        }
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

    private func makeLiveFolders(_ shell: Shell) -> LiveFolderController {
        let controller = LiveFolderController(tabs: shell.tabManager)
        controller.window = { [weak shell] in shell?.windowController?.window }
        controller.start()
        return controller
    }
}
