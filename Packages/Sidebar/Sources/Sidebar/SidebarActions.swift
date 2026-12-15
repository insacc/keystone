import AppKit
import AppShell
import BrowserCore
import EngineKit

/// Everything the sidebar does to tabs, folders and favorites, kept apart from
/// the views so it can be tested against an in-memory store.
@MainActor
final class SidebarActions {
    let tabs: TabManager
    var store: BrowserStore { tabs.store }

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    // MARK: Moving

    /// Moves an item to a drop destination, pinning or unpinning tabs that change section.
    func move(_ item: SidebarItem, to destination: DropDestination) async {
        do {
            if item.kind == .tab, item.section == .today, destination.section == .pinned {
                try await store.pin(item.id, parent: destination.parent, placement: destination.placement)
            } else {
                try await store.moveItem(item.id, to: item.spaceID, section: destination.section,
                                         parent: destination.parent, placement: destination.placement)
                if item.kind == .tab, item.section == .pinned, destination.section == .today {
                    try await store.updateItem(item.id) { $0.pinnedURL = nil }
                }
            }
        } catch {
            NSLog("Sidebar: move failed: \(error)")
        }
    }

    /// A URL dropped from outside (a link, a page) becomes a tab at the destination.
    func openDropped(_ url: URL, at destination: DropDestination) async {
        guard let space = tabs.activeSpaceID else { return }
        guard let item = try? await store.createTab(in: space, url: url.absoluteString,
                                                    section: destination.section, parent: destination.parent,
                                                    placement: destination.placement) else { return }
        await tabs.activate(item.id)
    }

    func togglePinned(_ item: SidebarItem) async {
        do {
            if item.section == .pinned {
                try await store.unpin(item.id)
            } else {
                try await store.pin(item.id)
            }
        } catch {
            NSLog("Sidebar: pin failed: \(error)")
        }
    }

    // MARK: Editing

    func rename(_ id: SidebarItemID, to title: String) async {
        try? await store.rename(id, to: title.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A copy of a tab right below it in Today (or at the top of Today for pinned tabs).
    @discardableResult
    func duplicate(_ item: SidebarItem) async -> SidebarItemID? {
        guard item.kind == .tab, let url = item.currentURL ?? item.pinnedURL else { return nil }
        let placement: Placement<SidebarItemID> = item.section == .today && item.parentID == nil ? .after(item.id) : .top
        let copy = try? await store.createTab(in: item.spaceID, url: url, title: item.title, section: .today,
                                              placement: placement)
        if let copy { await tabs.activate(copy.id) }
        return copy?.id
    }

    @discardableResult
    func newFolder(in space: SpaceID, parent: SidebarItemID? = nil) async -> SidebarItemID? {
        try? await store.createFolder(in: space, title: "New Folder", section: .pinned, parent: parent,
                                      placement: .bottom).id
    }

    func setCollapsed(_ folder: SidebarItem, _ collapsed: Bool) async {
        guard folder.kind == .folder, let payload = try? JSONText(FolderPayload(collapsed: collapsed)) else { return }
        try? await store.setPayload(folder.id, payload)
    }

    /// Loads the pinned URL again in a pinned tab that wandered off.
    func resetToPinnedURL(_ item: SidebarItem) async {
        guard let pinned = item.pinnedURL, let url = URL(string: pinned) else { return }
        if let tab = tabs.liveTab(for: item.id) {
            tab.load(url)
        } else {
            tabs.store.updateTab(item.id, url: pinned)
            await tabs.store.flush()
        }
    }

    /// Moves an item to the top of another space's Today (reloading its page there
    /// if that space uses another profile).
    func moveToSpace(_ item: SidebarItem, _ space: SpaceID) async {
        await tabs.moveToSpace(item.id, space)
    }

    /// Closes every Today tab of the active space (they go to the archive).
    func clearToday(_ ids: [SidebarItemID]) async {
        for id in ids { await tabs.close(id) }
    }

    func toggleMute(_ id: SidebarItemID) {
        guard let tab = tabs.liveTab(for: id) else { return }
        tab.setMuted(!tab.state.isMuted)
    }

    func close(_ item: SidebarItem) async {
        if item.kind == .folder {
            try? await store.deleteItem(item.id)
        } else if item.kind == .split {
            await tabs.archive(item.id, reason: .closed)
        } else {
            await tabs.close(item.id)
        }
    }

    // MARK: Favorites

    @discardableResult
    func addFavorite(_ item: SidebarItem) async -> Favorite? {
        guard let url = item.currentURL ?? item.pinnedURL else { return nil }
        return try? await store.addFavorite(url: url, title: item.displayTitle, faviconURL: item.faviconURL)
    }

    @discardableResult
    func addFavorite(url: URL, before: FavoriteID? = nil) async -> Favorite? {
        let match = tabs.contents.flattened.first { $0.currentURL == url.absoluteString }
        let placement: Placement<FavoriteID> = before.map { .before($0) } ?? .bottom
        return try? await store.addFavorite(url: url.absoluteString, title: match?.displayTitle ?? url.host() ?? "",
                                            faviconURL: match?.faviconURL, placement: placement)
    }

    /// Saves the favicon URL that open tabs report for each favorite's site, so the icon survives relaunches.
    func rememberFavicons(_ icons: [FavoriteID: String], of favorites: [Favorite]) async {
        for favorite in favorites {
            guard let icon = icons[favorite.id], icon != favorite.faviconURL else { continue }
            try? await store.updateFavorite(favorite.id, faviconURL: icon)
        }
    }

    /// Activates the active space's tab on the favorite's site, or opens one.
    func openFavorite(_ favorite: Favorite) async {
        guard let url = URL(string: favorite.url) else { return }
        if let match = FavoriteMatching.tab(for: favorite, in: tabs.contents.flattened) {
            await tabs.activate(match.id)
        } else {
            await tabs.openTab(url)
        }
    }
}

/// Links favorites to tabs by site (favorites do not own engine tabs yet).
enum FavoriteMatching {
    static func host(_ string: String?) -> String? {
        guard let string, let host = URL(string: string)?.host()?.lowercased() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func tab(for favorite: Favorite, in items: [SidebarItem]) -> SidebarItem? {
        guard let host = host(favorite.url) else { return nil }
        return items.first { $0.kind == .tab && host == Self.host($0.currentURL ?? $0.pinnedURL) }
    }

    static func matches(_ favorite: Favorite, url: URL?) -> Bool {
        guard let host = host(favorite.url) else { return false }
        return host == Self.host(url?.absoluteString)
    }
}
