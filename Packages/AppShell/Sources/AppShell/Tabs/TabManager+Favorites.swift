import BrowserCore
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
        await activate(item.id)
        return item.id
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
    func showInActiveSpace(_ item: SidebarItem) -> SidebarItem {
        guard isFavoriteSession(item.id), let space = activeSpaceID, item.spaceID != space,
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
        for (session, favorite) in favoriteSessions where removed.contains(favorite) {
            await endFavoriteSession(session)
        }
    }

    func endFavoriteSession(_ id: SidebarItemID) async {
        if activeItemID == id { await close(id) } else { discardTab(id) }
        favoriteSessions[id] = nil
        itemsByID[id] = nil
        windowState.activeItemBySpace = windowState.activeItemBySpace.filter { $0.value != id }
        persistWindowState()
    }
}
