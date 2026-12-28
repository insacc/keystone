import AppKit
import AppShell
import BrowserCore
import SwiftUI

/// Creates live folders and keeps their tabs in step with their sources.
///
/// Refreshes, collapses and dismissals can overlap, so every payload change reads and
/// writes the folder inside one store transaction.
@MainActor
final class LiveFolderController {
    let tabs: TabManager
    private let fetcher: LiveFolderFetcher
    private let now: () -> Date
    /// The window the creation sheet belongs to.
    var window: () -> NSWindow? = { nil }
    private var sheetWindow: NSWindow?
    private var inFlight: Set<SidebarItemID> = []
    private var loop: Task<Void, Never>?
    private var store: BrowserStore { tabs.store }

    init(tabs: TabManager, fetcher: LiveFolderFetcher = LiveFolderFetcher(), now: @escaping () -> Date = Date.init) {
        self.tabs = tabs
        self.fetcher = fetcher
        self.now = now
    }

    // MARK: Schedule

    /// Refreshes due folders shortly after launch, then checks every minute.
    func start() {
        loop?.cancel()
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            while !Task.isCancelled {
                await self?.refreshDue()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Refreshes every space's folders whose last attempt is old enough. All at once, so
    /// one slow source does not delay the others.
    func refreshDue() async {
        var due: [SidebarItemID] = []
        for space in tabs.spaces {
            let items = (try? await store.items(in: space.id)) ?? []
            due += items.filter { Self.live($0)?.isDue(at: now()) == true }.map(\.id)
        }
        await withTaskGroup(of: Void.self) { group in
            for folderID in due { group.addTask { await self.refresh(folderID) } }
        }
    }

    // MARK: Refreshing

    func refresh(_ folderID: SidebarItemID) async {
        guard inFlight.insert(folderID).inserted else { return }
        defer { inFlight.remove(folderID) }
        guard let folder = try? await store.item(folderID), let live = Self.live(folder) else { return }
        do {
            let startedAt = now()
            try await updateLive(folderID) { $0.lastAttemptAt = startedAt }
            let feed: LiveFolderFeed
            do throws(LiveFolderError) {
                feed = try await fetcher.fetch(live.source)
            } catch {
                let message = error.message
                try await updateLive(folderID) { $0.lastError = message }
                return
            }
            try await reconcile(folderID, with: feed)
            let finishedAt = now()
            let listed = Set(feed.entries.map(\.key))
            let present = try await tabIDs(in: folder)
            try await updateLive(folderID) { live in
                live.lastRefreshedAt = finishedAt
                live.lastError = nil
                live.dismissed = Array(live.dismissed.filter(listed.contains).suffix(LiveFolderPayload.maximumDismissed))
                live.added = live.added.filter { present.contains($0.key) }
            }
        } catch BrowserStoreError.notFound {
            // The folder was deleted meanwhile.
        } catch {
            NSLog("Sidebar: refreshing live folder \(folderID) failed: \(error)")
        }
    }

    /// Makes the tabs the folder added match the feed: removes, adds, retitles, then orders
    /// them. Splits, and tabs that came in through one, are the user's and stay as they are.
    private func reconcile(_ folderID: SidebarItemID, with feed: LiveFolderFeed) async throws {
        // Page titles not yet written would land on top of the feed's.
        await store.flush()
        guard let folder = try await store.item(folderID), let live = Self.live(folder) else { return }
        let items = try await store.items(in: folder.spaceID)
        let wanted = feed.entries.filter { !live.dismissed.contains($0.key) }.prefix(LiveFolderPayload.maximumItems)
        let wantedKeys = Set(wanted.map(\.key))

        var children = items.filter { $0.parentID == folderID }.sorted { $0.sortKey < $1.sortKey }
        for child in children where live.isAdded(child) && !wantedKeys.contains(child.pinnedURL ?? "") {
            guard try await isInFolder(child.id, folderID), !isOpen(child.id) else { continue }
            try await store.deleteItem(child.id)
            children.removeAll { $0.id == child.id }
        }

        var tabByKey = Dictionary(children.filter(live.isAdded).map { ($0.pinnedURL ?? "", $0) }) { first, _ in first }
        // Entries the user already has here, in a split or as a tab of their own.
        let splits = Set(children.filter { $0.kind == .split }.map(\.id))
        let panes = items.filter { $0.parentID.map(splits.contains) == true }
        let usersKeys = Set((panes + children.filter { !live.isAdded($0) }).compactMap(\.pinnedURL))
        var order = children.map(\.id)
        for entry in wanted {
            if let child = tabByKey[entry.key] {
                if child.title != entry.title { try await retitle(child.id, entry.title) }
            } else if !usersKeys.contains(entry.key), let created = try await add(entry, to: folder) {
                tabByKey[entry.key] = created
                order.append(created.id)
            }
        }
        try await arrange(wanted.compactMap { tabByKey[$0.key]?.id }, in: folder, currentOrder: order)
    }

    /// Adds an entry's tab, unless the user dismissed the entry during this refresh.
    private func add(_ entry: LiveFolderEntry, to folder: SidebarItem) async throws -> SidebarItem? {
        guard let current = try await store.item(folder.id) else { throw BrowserStoreError.notFound("\(folder.id)") }
        guard Self.live(current)?.dismissed.contains(entry.key) == false else { return nil }
        // Not `createTab`: it marks the tab as just used, and the most recently used tab is
        // what TabManager shows when a favorite closes or a space opens.
        let tab = SidebarItem(spaceID: folder.spaceID, parentID: folder.id, kind: .tab, section: folder.section,
                              pinnedURL: entry.key, currentURL: entry.key, title: entry.title, sortKey: "", createdAt: now())
        // Recorded first: a tab in the folder without a record would never be removed.
        try await updateLive(folder.id) { $0.added[tab.id] = entry.key }
        return try await store.insertItem(tab, placement: .bottom)
    }

    private func retitle(_ id: SidebarItemID, _ title: String) async throws {
        do {
            try await store.updateItem(id) { $0.title = title }
        } catch BrowserStoreError.notFound {
            // Removed meanwhile; the rest still refreshes.
        }
    }

    /// Puts `wanted` first, in order, moving only tabs that are out of place.
    private func arrange(_ wanted: [SidebarItemID], in folder: SidebarItem, currentOrder: [SidebarItemID]) async throws {
        var order = currentOrder
        var previous: SidebarItemID?
        var position = 0
        for id in wanted {
            if order.indices.contains(position), order[position] == id {
                previous = id
                position += 1
                continue
            }
            // Dragged out or removed meanwhile: leave it where it is.
            guard try await isInFolder(id, folder.id) else {
                order.removeAll { $0 == id }
                continue
            }
            do {
                try await store.moveItem(id, to: folder.spaceID, section: folder.section, parent: folder.id,
                                         placement: previous.map { .after($0) } ?? .top)
            } catch BrowserStoreError.notFound {
                continue
            }
            order.removeAll { $0 == id }
            order.insert(id, at: min(position, order.count))
            previous = id
            position += 1
        }
    }

    /// The same rule as `SidebarOutline.openItems`.
    private func isOpen(_ id: SidebarItemID) -> Bool {
        tabs.tabStates[id] != nil || tabs.activeItemID == id
    }

    private func isInFolder(_ id: SidebarItemID, _ folderID: SidebarItemID) async throws -> Bool {
        try await store.item(id)?.parentID == folderID
    }

    /// The tabs in the folder, including those in its splits.
    private func tabIDs(in folder: SidebarItem) async throws -> Set<SidebarItemID> {
        let items = try await store.items(in: folder.spaceID)
        let parents = Set([folder.id] + items.filter { $0.parentID == folder.id && $0.kind == .split }.map(\.id))
        return Set(items.filter { $0.kind == .tab && $0.parentID.map(parents.contains) == true }.map(\.id))
    }

    // MARK: Creating and removing

    /// Fetches the source, then adds a folder for it at the bottom of Pinned.
    /// Nothing is created when the fetch fails or the task is cancelled.
    @discardableResult
    func create(_ source: LiveFolderSource, in space: SpaceID) async throws(LiveFolderError) -> SidebarItemID {
        let feed = try await fetcher.fetch(source)
        guard !Task.isCancelled else { throw .notCreated }
        let createdAt = now()
        let live = LiveFolderPayload(source: source, lastAttemptAt: createdAt, lastRefreshedAt: createdAt)
        let folder = SidebarItem(spaceID: space, kind: .folder, section: .pinned, title: feed.title, sortKey: "",
                                 createdAt: createdAt, payload: try? JSONText(FolderPayload(live: live)))
        // A "Refresh" before the tabs are in would add them twice.
        inFlight.insert(folder.id)
        defer { inFlight.remove(folder.id) }
        do {
            try await store.insertItem(folder, placement: .bottom)
        } catch {
            NSLog("Sidebar: creating live folder failed: \(error)")
            throw .notCreated
        }
        do {
            try await reconcile(folder.id, with: feed)
        } catch {
            // The folder exists; its next refresh fills it.
            NSLog("Sidebar: filling live folder \(folder.id) failed: \(error)")
        }
        if Task.isCancelled {
            // In its own task: the store refuses writes from a cancelled one.
            await Task { [store] in try? await store.deleteItem(folder.id) }.value
            throw .notCreated
        }
        return folder.id
    }

    /// "Remove from Folder": closes and deletes the tab, and keeps its entry from coming back.
    func remove(_ child: SidebarItem) async {
        guard let folderID = child.parentID else { return }
        await tabs.close(child.id)
        // Dismissed first, so a refresh in between cannot add the entry again.
        if let key = child.pinnedURL { await dismiss(key, in: folderID) }
        try? await store.deleteItem(child.id)
    }

    /// Keeps an entry out of the folder while its source still lists it.
    func dismiss(_ key: String, in folderID: SidebarItemID) async {
        do {
            try await updateLive(folderID) { live in
                live.dismissed.removeAll { $0 == key }
                live.dismissed = Array((live.dismissed + [key]).suffix(LiveFolderPayload.maximumDismissed))
            }
            // A refresh may have added the entry back between a drag out and this write.
            guard let folder = try await store.item(folderID), let live = Self.live(folder) else { return }
            for item in try await store.items(in: folder.spaceID)
            where item.parentID == folderID && live.isAdded(item) && item.pinnedURL == key && !isOpen(item.id) {
                try await store.deleteItem(item.id)
            }
            // A tab dragged out is the user's from now on, even if a split brings it back.
            let present = try await tabIDs(in: folder)
            try await updateLive(folderID) { live in
                live.added = live.added.filter { $0.value != key || present.contains($0.key) }
            }
        } catch {
            NSLog("Sidebar: dismissing an entry of \(folderID) failed: \(error)")
        }
    }

    // MARK: Payload

    static func live(_ item: SidebarItem) -> LiveFolderPayload? {
        item.kind == .folder ? FolderPayload.decode(item).live : nil
    }

    private func updateLive(_ folderID: SidebarItemID,
                            _ change: @escaping @Sendable (inout LiveFolderPayload) -> Void) async throws {
        try await store.updateItem(folderID) { item in
            var payload = FolderPayload.decode(item)
            guard var live = payload.live else { return }
            change(&live)
            payload.live = live
            if let encoded = try? JSONText(payload) { item.payload = encoded }
        }
    }

    // MARK: Sheet

    func showNewFolderSheet() {
        guard let window = window(), let space = tabs.activeSpaceID, sheetWindow == nil else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let model = LiveFolderSheetModel(controller: self, space: space) { [weak self, weak window, weak sheet] in
            if let sheet { window?.endSheet(sheet) }
            self?.sheetWindow = nil
        }
        sheet.contentViewController = NSHostingController(rootView: LiveFolderSheet(model: model))
        sheetWindow = sheet
        window.beginSheet(sheet)
    }
}
