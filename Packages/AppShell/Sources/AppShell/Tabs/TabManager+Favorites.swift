import BrowserCore
import EngineKit
import Foundation

/// Favorites own their pages: each has one session per profile, outside the sidebar's tabs.
extension TabManager {
    /// The item a favorite's page runs as in a space (the active one by default).
    public func favoriteSessionID(for favorite: FavoriteID, in space: SpaceID? = nil) -> SidebarItemID? {
        guard let space = space ?? activeSpaceID, let profile = profileID(of: space) else { return nil }
        return SidebarItemID("favorite:\(favorite):\(profile)")
    }

    public func isFavoriteSession(_ id: SidebarItemID) -> Bool { favoriteSessions[id] != nil }

    /// Shows a favorite's page, creating or restoring it. Adds nothing to the sidebar.
    @discardableResult
    public func openFavorite(_ favorite: Favorite) async -> SidebarItemID? {
        guard URL(string: favorite.url) != nil, let space = activeSpaceID,
              let item = registerFavoriteSession(favorite, in: space) else { return nil }
        await activate(item.id, in: currentSession)
        return item.id
    }

    /// Turns a sidebar tab into a new favorite. The tab leaves the sidebar and its page, as it is,
    /// becomes the favorite's own page (it reloads only when the space's profile differs).
    @discardableResult
    public func moveToFavorites(_ id: SidebarItemID, placement: Placement<FavoriteID> = .bottom) async -> Favorite? {
        let window = currentSession
        guard !isFavoriteSession(id), let item = await resolveItem(id), item.kind == .tab else { return nil }
        if let parent = item.parentID, itemsByID[parent]?.kind == .split { return nil }  // panes move with their split
        let page = tabStates[id]
        // The live page comes first: the item's saved URL is written in batches and can lag behind.
        guard let url = page?.url?.absoluteString ?? item.currentURL ?? item.pinnedURL else { return nil }
        let favicon = page?.faviconURL?.absoluteString ?? item.faviconURL
        guard let favorite = try? await store.addFavorite(url: url, title: item.displayTitle,
                                                          faviconURL: favicon, placement: placement),
              let favoritePage = registerFavoriteSession(favorite, in: item.spaceID) else { return nil }
        let wasActive = window.activeItemID == id
        closedItems.insert(id)  // stale contents must not bring the row back, nor mark it active
        for other in sessions where other !== window && other.activeItemID == id { show(nil, in: other) }
        handOverPage(of: item, to: favoritePage)
        lastActivated[favoritePage.id] = lastActivated.removeValue(forKey: id)
        for session in sessions {
            session.activeItemBySpace = session.activeItemBySpace.mapValues { $0 == id ? favoritePage.id : $0 }
        }
        if wasActive { await activate(favoritePage.id, in: window) }
        await store.flush()
        do {
            try await store.deleteItem(id)
        } catch {
            NSLog("TabManager: cannot remove \(id) after moving it to Favorites: \(error)")
        }
        itemsByID[id] = nil
        persistWindowState()
        return favorite
    }

    /// Makes a tab's live page the favorite's own; a page in another profile closes instead.
    private func handOverPage(of item: SidebarItem, to favoritePage: SidebarItem) {
        guard let tab = liveTabs.removeValue(forKey: item.id) else { return }
        itemByTab[ObjectIdentifier(tab)] = nil
        tasks.removeValue(forKey: "tab-\(item.id)")?.cancel()
        tabStates[item.id] = nil
        recordedVisit[favoritePage.id] = recordedVisit.removeValue(forKey: item.id)
        if tab.profile === engineProfile(for: item.spaceID) {
            track(tab, as: favoritePage)
        } else {
            for session in sessions where session.activeTab === tab { session.activeTab = nil }
            tab.close()
        }
    }

    private func registerFavoriteSession(_ favorite: Favorite, in space: SpaceID) -> SidebarItem? {
        guard let id = favoriteSessionID(for: favorite.id, in: space) else { return nil }
        // Pinned: closing it never archives it, and its cross-site links open in Peek.
        let item = SidebarItem(id: id, spaceID: space, kind: .tab, section: .pinned, pinnedURL: favorite.url,
                               currentURL: favorite.url, title: favorite.title, faviconURL: favorite.faviconURL,
                               sortKey: favorite.sortKey)
        itemsByID[id] = item
        favoriteSessions[id] = favorite.id
        return item
    }

    /// Rebuilds the session a space had selected before a relaunch.
    func restoreFavoriteSession(_ id: SidebarItemID, in space: SpaceID) async -> SidebarItem? {
        let favorites = (try? await store.favorites()) ?? []
        guard let favorite = favorites.first(where: { favoriteSessionID(for: $0.id, in: space) == id }) else { return nil }
        return registerFavoriteSession(favorite, in: space)
    }

    /// Whether an item can show in a space. A session cannot once the space uses another profile.
    func canShow(_ item: SidebarItem, in space: SpaceID) -> Bool {
        guard let favorite = favoriteSessions[item.id] else { return true }
        return favoriteSessionID(for: favorite, in: space) == item.id
    }

    /// A session follows the user between spaces of its profile instead of switching space.
    func showInActiveSpace(_ item: SidebarItem, in session: WindowSession) -> SidebarItem {
        guard isFavoriteSession(item.id), let space = session.activeSpaceID, item.spaceID != space,
              canShow(item, in: space) else { return item }
        var moved = item
        moved.spaceID = space
        itemsByID[item.id] = moved
        return moved
    }

    /// Ends the sessions of favorites that were removed.
    func observeFavorites() {
        tasks["favorites"] = Task { [weak self, store] in
            do {
                for try await favorites in store.observeFavorites() { await self?.favoritesChanged(favorites) }
            } catch {}
        }
    }

    /// Compares with the previous list: one fetched before a favorite was added can arrive
    /// after its session opened, so a missing favorite alone does not mean it was removed.
    private func favoritesChanged(_ favorites: [Favorite]) async {
        let current = Set(favorites.map(\.id))
        let removed = knownFavorites.subtracting(current)
        knownFavorites = current
        for (page, favorite) in favoriteSessions where removed.contains(favorite) {
            await endFavoriteSession(page)
        }
    }

    func endFavoriteSession(_ id: SidebarItemID) async {
        if activeItemID == id { await close(id) } else { discardTab(id) }
        favoriteSessions[id] = nil
        itemsByID[id] = nil
        deselect([id])
    }
}
