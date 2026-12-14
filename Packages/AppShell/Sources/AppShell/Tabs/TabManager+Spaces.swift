import BrowserCore
import EngineKit
import Foundation

extension TabManager {
    /// The active space's tab used last; without any history, its first Today tab, else its first pinned one.
    func mostRecentItem() -> SidebarItem? {
        let all = contents.flattened.filter { $0.kind == .tab }
        let today = all.filter { $0.section == .today }
        let pinned = all.filter { $0.section == .pinned }
        let used = (today + pinned).filter { $0.lastActiveAt != nil }
        return used.max { ($0.lastActiveAt ?? .distantPast) < ($1.lastActiveAt ?? .distantPast) }
            ?? today.first ?? pinned.first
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
        let changesProfile = moveChangesProfile(id, to: space)
        let wasActive = activeItemID == id
        let next = wasActive ? neighbour(of: id) : nil
        do {
            try await store.moveItem(id, to: space, section: .today, placement: .top)
        } catch {
            NSLog("TabManager: cannot move \(id) to \(space): \(error)")
            return
        }
        itemsByID[id]?.spaceID = space
        itemsByID[id]?.section = .today
        windowState.activeItemBySpace[space] = id
        if changesProfile { discardTab(id) } else { liveTabs[id]?.setHidden(true) }
        if wasActive {
            if let next {
                await activate(next)
            } else {
                show(nil)
                windowState.activeItemBySpace[item.spaceID] = nil
            }
        }
        persistWindowState()
    }

    /// Deletes a space. Its tabs are archived into `fallback` (they stay findable
    /// in the Library); switches there first if the space is showing.
    func deleteSpace(_ id: SpaceID, archivingInto fallback: SpaceID) async throws {
        guard id != fallback else { throw BrowserStoreError.invalidMove("fallback is the deleted space") }
        if activeSpaceID == id { await switchToSpace(fallback) }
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
        windowState.activeItemBySpace[id] = nil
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
