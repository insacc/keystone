import BrowserCore
import DesignSystem
import EngineKit
import Foundation

// Housekeeping, engine events and window state for TabManager.
extension TabManager {
    // MARK: Background housekeeping

    /// Unloads live tabs that are inactive, silent and idle. Returns their ids.
    @discardableResult
    public func unloadIdleTabs() -> [SidebarItemID] {
        guard idleUnloadMinutes > 0 else { return [] }
        let cutoff = now().addingTimeInterval(-Double(idleUnloadMinutes) * 60)
        var unloaded: [SidebarItemID] = []
        let inUse = sessions.reduce(into: Set(sessions.compactMap(\.activeItemID))) { $0.formUnion($1.visibleItemIDs) }
        for (id, tab) in liveTabs where !inUse.contains(id)
            && !tab.state.isUnloaded && !tab.state.isAudible {
            if (lastActivated[id] ?? .distantPast) < cutoff {
                tab.unload()
                unloaded.append(id)
            }
        }
        return unloaded
    }

    /// Items on screen count as used until they leave it, not only when opened.
    func markVisibleItemsActive() {
        for session in sessions { markVisibleItemsActive(in: session) }
    }

    func markVisibleItemsActive(in session: WindowSession) {
        for id in session.visibleItemIDs where !closedItems.contains(id) {
            store.markActive(id, at: now())
        }
    }

    /// Archives stale Today tabs (BrowserCore rules) except audible ones and those
    /// active in a window, and closes their engine tabs.
    public func archiveStaleTabs() async {
        let keep = Set(liveTabs.filter { $0.value.state.isAudible }.keys).union(sessions.compactMap(\.activeItemID))
        guard (try? await store.archiveStaleTabs(at: now(), keeping: keep)) != nil else { return }
        for id in Array(liveTabs.keys) where !isFavoriteSession(id) {
            guard (try? await store.item(id)) == nil else { continue }
            discardTab(id)
            itemsByID[id] = nil
            closedItems.insert(id)
        }
    }

    /// Archives one item (a tab, or a folder with its tabs) and closes its engine
    /// tabs. The active item is replaced by a neighbour.
    public func archive(_ id: SidebarItemID, reason: ArchiveEntry.Reason) async {
        let session = currentSession
        if id == session.activeItemID {
            if let next = neighbour(of: id, in: session) { await activate(next, in: session) } else { show(nil, in: session) }
        }
        let members = ((try? await store.items(in: item(id)?.spaceID ?? activeSpaceID ?? SpaceID(""))) ?? [])
            .filter { $0.id == id || $0.parentID == id }
        await store.flush()
        guard (try? await store.archive(id, reason: reason)) != nil else { return }
        deselect(Set(members.map(\.id) + [id]), except: session)
        for member in members.map(\.id) + [id] {
            discardTab(member)
            itemsByID[member] = nil
            closedItems.insert(member)
        }
    }

    /// Runs unloading every minute; every ten minutes records use of the items on
    /// screen and archives.
    public func startHousekeeping() {
        tasks["housekeeping"] = Task { [weak self] in
            var minute = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                self.unloadIdleTabs()
                minute += 1
                if minute % 10 == 0 {
                    self.markVisibleItemsActive()
                    if self.archivesStaleTabsAutomatically { await self.archiveStaleTabs() }
                }
            }
        }
    }

    // MARK: Engine events

    func itemID(for tab: any EngineTab) -> SidebarItemID? { itemByTab[ObjectIdentifier(tab)] }

    func tabStateChanged(_ id: SidebarItemID, _ state: TabState) {
        // A closed page's last updates can arrive after it closed; they must not bring its state back.
        guard liveTabs[id] != nil else { return }
        let previous = tabStates[id]
        tabStates[id] = state
        guard !state.isUnloaded else { return }
        rememberFavicon(state, previous: previous)
        let changed = state.url?.absoluteString != previous?.url?.absoluteString || state.title != previous?.title
            || state.faviconURL?.absoluteString != previous?.faviconURL?.absoluteString
        if changed, !isFavoriteSession(id) { savePageDetails(state, for: id) }
        recordHistory(id, state)
    }

    /// Writes a page's URL, title and icon URL to its sidebar item.
    func savePageDetails(_ state: TabState, for id: SidebarItemID) {
        store.updateTab(id, url: state.url?.absoluteString, title: state.title.isEmpty ? nil : state.title,
                        faviconURL: state.faviconURL?.absoluteString)
    }

    /// Keeps a page's icon for when the tab is not loaded. Only new bytes count: after a
    /// navigation the state briefly pairs the new icon URL with the last page's image.
    func rememberFavicon(_ state: TabState, previous: TabState?) {
        guard let data = state.faviconData, data != previous?.faviconData,
              let url = state.faviconURL?.absoluteString else { return }
        FaviconCache.shared.store(data, for: url)
    }

    private func recordHistory(_ id: SidebarItemID, _ state: TabState) {
        guard !state.isLoading, let url = state.url, ["http", "https"].contains(url.scheme ?? ""),
              let space = itemsByID[id]?.spaceID ?? activeSpaceID,
              let profile = spaces.first(where: { $0.id == space })?.profileID else { return }
        let last = recordedVisit[id]
        if last?.url == url {
            if last?.title != state.title, !state.title.isEmpty {
                recordedVisit[id] = (url, state.title)
                Task { try? await store.updateHistoryTitle(profile: profile, url: url.absoluteString, title: state.title) }
            }
            return
        }
        recordedVisit[id] = (url, state.title)
        Task { try? await store.recordVisit(profile: profile, url: url.absoluteString, title: state.title, at: now()) }
    }

    /// A page asked for a new tab: background tabs open right below the opener.
    func openRequested(_ url: URL, from opener: any EngineTab, disposition: NewTabDisposition,
                       userGesture: Bool = false) async {
        // The opener's window, which need not be the focused one.
        let session = itemID(for: opener).flatMap { self.session(showing: $0) } ?? currentSession
        // A feature (Air Traffic Control) may open it elsewhere.
        if eventHooks.newTab?(url, opener, disposition) == true { return }
        // Peek shows clicked links over the opener.
        if userGesture, eventHooks.peek?(url, opener, disposition) == true { return }
        await openTab(url, placement: await placement(below: opener), activate: disposition != .background, in: session)
    }

    /// Opens the previous or next page of a tab's history in a background tab; the tab itself stays put.
    public func openHistoryPage(_ direction: HistoryDirection, of tab: any EngineTab) async {
        guard let url = tab.historyURL(direction) else { return }
        await openTab(url, placement: await placement(below: tab), activate: false)
    }

    /// Right below the opener when it is a top-level Today tab, else the top of Today.
    private func placement(below opener: any EngineTab) async -> Placement<SidebarItemID> {
        guard let openerID = itemID(for: opener), let item = await resolveItem(openerID),
              item.section == .today, item.parentID == nil else { return .top }
        return .after(item.id)
    }

    func tabClosedByEngine(_ tab: any EngineTab) {
        if let id = itemID(for: tab) {
            // window.close() or a crash at quit: keep the item, drop the engine tab.
            liveTabs[id] = nil
            itemByTab[ObjectIdentifier(tab)] = nil
            tasks.removeValue(forKey: "tab-\(id)")?.cancel()
            tabStates[id] = nil
            for session in sessions where session.activeItemID == id { session.activeTab = nil }
        }
        onTabClosed?(tab)
    }

    // MARK: Window state

    /// Records the window frame and sidebar width (saved shortly after).
    public func updateWindowGeometry(frame: CGRect?, sidebarWidth: Double?) {
        if let frame {
            windowState.frame = WindowState.Rect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
        }
        if let sidebarWidth { windowState.sidebarWidth = sidebarWidth }
        persistWindowState()
    }

    func persistWindowState() {
        copyPrimarySession()
        tasks["window-state"]?.cancel()
        tasks["window-state"] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            try? await self.store.saveWindowState(self.windowState)
        }
    }

    /// One window is saved: the primary one.
    private func copyPrimarySession() {
        windowState.activeSpaceID = primarySession.activeSpaceID
        windowState.activeItemBySpace = primarySession.activeItemBySpace
    }

    /// Saves everything pending now (call before quitting).
    public func saveNow() async {
        tasks["window-state"]?.cancel()
        copyPrimarySession()
        try? await store.saveWindowState(windowState)
        markVisibleItemsActive()
        await store.flush()
    }
}

/// Setting keys owned by AppShell.
public enum SettingKeys {
    public static let searchTemplate = "appshell.searchTemplate"
    public static let idleUnloadMinutes = "appshell.idleUnloadMinutes"
    /// A `StartupBehaviour` value.
    public static let startup = "appshell.startup"
}

/// What the window shows at launch.
public enum StartupBehaviour {
    /// Re-select the tab that was active (default).
    public static let restore = "restore"
    /// Start with nothing selected and a new tab.
    public static let newTab = "newTab"
}
