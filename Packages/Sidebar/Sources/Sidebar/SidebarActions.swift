import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit

/// Everything the sidebar does to tabs, folders and favorites, kept apart from
/// the views so it can be tested against an in-memory store.
@MainActor
final class SidebarActions {
    let tabs: TabManager
    var store: BrowserStore { tabs.store }
    /// Called with the pinned URL of a tab dragged out of a live folder, and the folder.
    var onLeaveLiveFolder: ((String, SidebarItemID) async -> Void)?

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
            return
        }
        if item.kind == .tab, let key = item.pinnedURL, let parent = item.parentID, parent != destination.parent,
           let folder = tabs.item(parent), FolderPayload.decode(folder).live != nil {
            await onLeaveLiveFolder?(key, parent)
        }
    }

    /// A URL dropped from outside (a link, a page) becomes a tab at the destination, shown in the
    /// window it was dropped on. A drop does not focus that window, so `space` and `session` are its own.
    func openDropped(_ url: URL, at destination: DropDestination, space: SpaceID, in session: WindowSession) async {
        guard let item = try? await store.createTab(in: space, url: url.absoluteString,
                                                    section: destination.section, parent: destination.parent,
                                                    placement: destination.placement) else { return }
        await tabs.activate(item.id, in: session)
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
        guard folder.kind == .folder else { return }
        // In one transaction: a live folder keeps its source here too, and may be refreshing.
        try? await store.updateItem(folder.id) { item in
            var payload = FolderPayload.decode(item)
            payload.collapsed = collapsed
            if let encoded = try? JSONText(payload) { item.payload = encoded }
        }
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

    /// Mutes or unmutes every live tab among `ids` (a split's panes).
    func setMuted(_ ids: [SidebarItemID], muted: Bool) {
        for id in ids { tabs.liveTab(for: id)?.setMuted(muted) }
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

    /// Moves a tab into Favorites: its row leaves the sidebar and its page becomes the favorite's.
    @discardableResult
    func moveToFavorites(_ item: SidebarItem, before: FavoriteID? = nil) async -> Favorite? {
        let placement: Placement<FavoriteID> = before.map { .before($0) } ?? .bottom
        return await tabs.moveToFavorites(item.id, placement: placement)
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

    /// Shows the favorite's own page; the tab list stays as it is.
    func openFavorite(_ favorite: Favorite) async {
        await tabs.openFavorite(favorite)
    }
}

// MARK: Favorite menu

extension SidebarActions {
    /// The active tab's state when it shows a web page.
    /// Reads `tabStates`, which is observed; `activeTab.state` is not.
    var currentPage: TabState? {
        guard let id = tabs.activeItemID, let state = tabs.tabStates[id],
              let url = state.url, FavoriteMatching.isWebPage(url) else { return nil }
        return state
    }

    /// The favorite's own page when loaded, else a loaded sidebar tab on its site: the active one
    /// first, then the first in the space. Never another favorite's page.
    /// `session` is the window's (the focused one's by default).
    func loadedTab(for favorite: Favorite, in session: WindowSession? = nil) -> SidebarItem? {
        let session = session ?? tabs.currentSession
        guard let space = session.activeSpaceID else { return nil }
        if let pageID = tabs.favoriteSessionID(for: favorite.id, in: space), let page = tabs.tabStates[pageID],
           !page.isUnloaded, let item = tabs.item(pageID) { return item }
        func isMatch(_ item: SidebarItem) -> Bool {
            // Right after a space switch the window still lists the previous space's tabs.
            guard item.kind == .tab, item.spaceID == space, !tabs.isFavoriteSession(item.id),
                  let state = tabs.tabStates[item.id], !state.isUnloaded else { return false }
            return FavoriteMatching.matches(favorite, url: state.url)
        }
        if let active = session.activeItemID.flatMap({ tabs.item($0) }), isMatch(active) { return active }
        return session.contents.flattened.first(where: isMatch)
    }

    func canReplaceURL(of favorite: Favorite) -> Bool {
        guard let url = currentPage?.url else { return false }
        return !FavoriteMatching.isSamePage(favorite.url, url)
    }

    func canResetURL(of favorite: Favorite) -> Bool {
        guard let item = loadedTab(for: favorite), let url = tabs.tabStates[item.id]?.url else { return false }
        return !FavoriteMatching.isSamePage(favorite.url, url)
    }

    /// Points the favorite at the active tab's page. On the same site it keeps its
    /// title and icon; on another site it takes the new page's.
    func replaceURLWithCurrentPage(_ favorite: Favorite) async {
        guard let page = currentPage, let url = page.url else { return }
        let address = url.absoluteString
        if FavoriteMatching.matches(favorite, url: url) {
            await update(favorite, url: address)
            return
        }
        // While loading, the title and icon may still be the previous page's.
        let pageTitle = page.isLoading ? "" : page.title
        let pageIcon = page.isLoading ? nil : page.faviconURL.flatMap { icon in
            FavoriteMatching.isWebPage(icon) ? icon.absoluteString : nil
        }
        await update(favorite, url: address, title: pageTitle.isEmpty ? url.host() ?? address : pageTitle,
                     faviconURL: pageIcon ?? FaviconCache.fallbackURL(forPage: address))
    }

    /// Saves a typed address. Anything that is not a web address is ignored. The title stays;
    /// on another site the icon falls back to that site's, so the old one doesn't remain.
    func editURL(of favorite: Favorite, to input: String) async {
        // An empty search template turns input that is not an address into nil instead of a search.
        guard let url = AddressInput.url(for: input, searchTemplate: ""), FavoriteMatching.isWebPage(url),
              url.host() != nil, url.absoluteString != favorite.url else { return }
        let address = url.absoluteString
        let isSameSite = FavoriteMatching.matches(favorite, url: url)
        await update(favorite, url: address, faviconURL: isSameSite ? nil : FaviconCache.fallbackURL(forPage: address))
    }

    func resetToFavoriteURL(_ favorite: Favorite) async {
        guard let item = loadedTab(for: favorite), let url = URL(string: favorite.url) else { return }
        tabs.liveTab(for: item.id)?.load(url)
        await tabs.activate(item.id)
    }

    func renameFavorite(_ favorite: Favorite, to title: String) async {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, trimmedTitle != favorite.title else { return }
        await update(favorite, title: trimmedTitle)
    }

    func duplicateFavorite(_ favorite: Favorite) async {
        guard let url = URL(string: favorite.url) else { return }
        await tabs.openTab(url)
    }

    func copyURL(of favorite: Favorite) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(favorite.url, forType: .string)
    }

    func removeFavorite(_ favorite: Favorite) async {
        do {
            try await store.removeFavorite(favorite.id)
        } catch {
            NSLog("Sidebar: removing favorite failed: \(error)")
        }
    }

    /// Nil leaves a field as it is. A favorite removed in the meantime is only logged.
    private func update(_ favorite: Favorite, url: String? = nil, title: String? = nil, faviconURL: String? = nil) async {
        do {
            try await store.updateFavorite(favorite.id, url: url, title: title, faviconURL: faviconURL)
        } catch {
            NSLog("Sidebar: updating favorite failed: \(error)")
        }
    }
}

/// Matches favorites to pages by site, for favicons and for the menu when a favorite's own page is closed.
enum FavoriteMatching {
    static func host(_ string: String?) -> String? {
        guard let string, let host = URL(string: string)?.host()?.lowercased() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func matches(_ favorite: Favorite, url: URL?) -> Bool {
        guard let host = host(favorite.url) else { return false }
        return host == Self.host(url?.absoluteString)
    }
    static func isWebPage(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// Same address, ignoring one trailing slash (imports may save `https://a.test`).
    static func isSamePage(_ saved: String, _ url: URL) -> Bool {
        func trimmed(_ address: String) -> String {
            address.hasSuffix("/") ? String(address.dropLast()) : address
        }
        return trimmed(saved) == trimmed(url.absoluteString)
    }
}
