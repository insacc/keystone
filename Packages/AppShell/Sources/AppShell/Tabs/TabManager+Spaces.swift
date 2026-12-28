import BrowserCore
import EngineKit
import Foundation

extension TabManager {
    /// The window's space's tab used last; without any history, its first Today tab, else its first
    /// pinned one. Pages on screen in another window stay there.
    func mostRecentItem(in session: WindowSession) -> SidebarItem? {
        let all = session.contents.flattened.filter { $0.kind == .tab && !isShown($0.id, outside: session) }
        let today = all.filter { $0.section == .today }
        let pinned = all.filter { $0.section == .pinned }
        let used = (today + pinned).filter { $0.lastActiveAt != nil }
        return used.max { ($0.lastActiveAt ?? .distantPast) < ($1.lastActiveAt ?? .distantPast) }
            ?? today.first ?? pinned.first
    }

    /// What a space shows when switched to: its remembered item, else its most recent tab.
    /// Only `requested` may be on screen in another window.
    func itemToShow(in space: SpaceID, restoringSelection: Bool, requested: SidebarItemID? = nil,
                    session: WindowSession) async -> SidebarItem? {
        guard restoringSelection else { return nil }
        if let id = session.activeItemBySpace[space], id == requested || !isShown(id, outside: session) {
            if let item = itemsByID[id] {
                if canShow(item, in: space) { return item }
            } else if let item = await restoreFavoriteSession(id, in: space) {
                return item
            }
        }
        return mostRecentItem(in: session)
    }

    /// The item to select after `id` closes: the next tab below it, else above, else the first pinned.
    /// A favorite is not in the list: the tab used last follows it. Tabs on screen in another
    /// window are passed over, so closing one here never takes that window's page.
    func neighbour(of id: SidebarItemID, in session: WindowSession) -> SidebarItemID? {
        // `contents` can lag behind closes that the observation has not delivered yet.
        let tabs = session.contents.flattened.filter {
            $0.kind == .tab && !closedItems.contains($0.id) && ($0.id == id || !isShown($0.id, outside: session))
        }
        if isFavoriteSession(id) {
            let used = { (item: SidebarItem) in self.lastActivated[item.id] ?? item.lastActiveAt ?? .distantPast }
            return tabs.max { used($0) < used($1) }?.id
        }
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return tabs.first?.id }
        if index + 1 < tabs.count { return tabs[index + 1].id }
        if index > 0 { return tabs[index - 1].id }
        return nil
    }
}

// Moving tabs between spaces, deleting spaces and profiles.
public extension TabManager {
    /// Every profile, by name.
    var profileList: [Profile] { profiles.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    /// Where a profile keeps its engine data (cookies, storage, cache).
    func storageURL(of profile: Profile) -> URL {
        engineStorageRoot.appendingPathComponent(profile.storageDir)
    }

    /// Whether moving an item to `space` changes the profile its page runs in.
    func moveChangesProfile(_ id: SidebarItemID, to space: SpaceID) -> Bool {
        guard let item = item(id) else { return false }
        return profileID(of: item.spaceID) != profileID(of: space)
    }

    /// Moves an item to the top of another space's Today. The active space
    /// selects a neighbour if the item was showing; a tab whose profile changes
    /// is closed here and reloads in its new profile when next shown.
    func moveToSpace(_ id: SidebarItemID, _ space: SpaceID) async {
        guard let item = await resolveItem(id), item.spaceID != space else { return }
        let session = currentSession
        let changesProfile = moveChangesProfile(id, to: space)
        let wasActive = session.activeItemID == id
        let next = wasActive ? neighbour(of: id, in: session) : nil
        do {
            try await store.moveItem(id, to: space, section: .today, placement: .top)
        } catch {
            NSLog("TabManager: cannot move \(id) to \(space): \(error)")
            return
        }
        itemsByID[id]?.spaceID = space
        itemsByID[id]?.section = .today
        // A split's panes move with it.
        deselect(Set([id] + itemsByID.values.filter { $0.parentID == id }.map(\.id)), except: session)
        session.activeItemBySpace[space] = id
        if changesProfile { discardTab(id) } else { liveTabs[id]?.setHidden(true) }
        if wasActive {
            if let next {
                await activate(next, in: session)
            } else {
                show(nil, in: session)
                session.activeItemBySpace[item.spaceID] = nil
            }
        }
        persistWindowState()
    }

    /// Deletes a space. Its tabs are archived into `fallback` (they stay findable
    /// in the Library); windows showing the space switch there first.
    func deleteSpace(_ id: SpaceID, archivingInto fallback: SpaceID) async throws {
        guard id != fallback else { throw BrowserStoreError.invalidMove("fallback is the deleted space") }
        for session in sessions where session.activeSpaceID == id {
            await switchToSpace(fallback, restoringSelection: true, in: session)
        }
        for page in Array(favoriteSessions.keys) where itemsByID[page]?.spaceID == id {
            await endFavoriteSession(page)
        }
        await store.flush()
        let items = try await store.items(in: id)
        for item in items where item.kind == .tab {
            discardTab(item.id)
            itemsByID[item.id] = nil
        }
        // Top-level items carry their folder contents with them.
        for item in items where item.parentID == nil {
            try await store.moveItem(item.id, to: fallback, section: .today, placement: .bottom)
            try await store.archive(item.id, reason: .manual)
            closedItems.insert(item.id)
        }
        try await store.deleteSpace(id)
        for session in sessions { session.activeItemBySpace[id] = nil }
        persistWindowState()
    }

    /// Deletes a profile no space uses, and its data on disk.
    func deleteProfile(_ id: ProfileID) async throws {
        guard let profile = profiles[id] else { return }
        try await store.deleteProfile(id)
        for (item, tab) in liveTabs where tab.profile === engineProfiles[id] { discardTab(item) }
        engineProfiles[id] = nil
        profiles[id] = nil
        let url = storageURL(of: profile)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    /// The space `offset` places after (negative: before) the active one; nil past either end.
    func adjacentSpace(_ offset: Int) -> SpaceID? {
        guard let index = spaces.firstIndex(where: { $0.id == activeSpaceID }) else { return spaces.first?.id }
        let target = index + offset
        return spaces.indices.contains(target) ? spaces[target].id : nil
    }
}

extension TabManager {
    func profileID(of space: SpaceID) -> ProfileID? {
        spaces.first { $0.id == space }?.profileID
    }
}
