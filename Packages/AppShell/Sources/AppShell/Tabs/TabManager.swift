import AppKit
import BrowserCore
import EngineKit
import Observation

/// Connects BrowserCore's sidebar items to live engine tabs.
///
/// - Engine tabs are created lazily, the first time an item is activated (or
///   when a page opens a background tab).
/// - Tabs idle for `idleUnloadMinutes` (and silent) are unloaded; they come back
///   on activation.
/// - Tab URL, title and favicon flow back into BrowserCore; visits into history.
@MainActor
@Observable
public final class TabManager {
    public let store: BrowserStore
    @ObservationIgnored let engine: any Engine
    @ObservationIgnored let engineStorageRoot: URL

    public private(set) var spaces: [Space] = []
    public private(set) var activeSpaceID: SpaceID?
    /// The active space's sidebar.
    public private(set) var contents = SpaceContents(items: [])
    public private(set) var activeItemID: SidebarItemID?
    /// The tab on screen (nil: nothing selected).
    public internal(set) var activeTab: (any EngineTab)?
    /// Latest engine state of every live tab, by item.
    public internal(set) var tabStates: [SidebarItemID: TabState] = [:]

    /// Search URL template (`%s` = query) for address-bar input that is not a URL.
    public var searchTemplate = AddressInput.defaultSearchTemplate
    /// Inactive, silent tabs are unloaded after this long. 0 disables.
    public var idleUnloadMinutes = 30
    /// Housekeeping archives stale Today tabs every ten minutes unless a feature
    /// (Archive) takes that over and sets this to false.
    @ObservationIgnored public var archivesStaleTabsAutomatically = true
    /// Items on screen together with the given active one, itself included
    /// (Split View's panes). Nil shows the active tab alone.
    @ObservationIgnored public var pageGroup: (@MainActor (SidebarItemID) -> [SidebarItemID])?
    /// Items whose pages are on screen (the active one and its page group).
    public private(set) var visibleItemIDs: Set<SidebarItemID> = []
    /// Split id → the pane focused in it last.
    @ObservationIgnored var focusedPane: [SidebarItemID: SidebarItemID] = [:]

    /// Shows a page-opened popup (OAuth, payments) in its own small window.
    @ObservationIgnored public var popupPresenter: ((any EngineTab, PopupRequest) -> Void)?
    /// Called when a live tab closes for good (popups included).
    @ObservationIgnored public var onTabClosed: ((any EngineTab) -> Void)?
    /// Page events features can take over (context menu, permissions, downloads, full screen).
    @ObservationIgnored public let eventHooks = TabEventHooks()

    // Internal (not private) so TabManager+Events.swift can reach them.
    @ObservationIgnored var liveTabs: [SidebarItemID: any EngineTab] = [:]
    @ObservationIgnored var itemByTab: [ObjectIdentifier: SidebarItemID] = [:]
    @ObservationIgnored var lastActivated: [SidebarItemID: Date] = [:]
    @ObservationIgnored var recordedVisit: [SidebarItemID: (url: URL, title: String)] = [:]
    @ObservationIgnored var engineProfiles: [ProfileID: any EngineProfile] = [:]
    @ObservationIgnored var profiles: [ProfileID: Profile] = [:]
    @ObservationIgnored var itemsByID: [SidebarItemID: SidebarItem] = [:]
    /// Items this manager archived (ids are never reused; restores get new ids).
    @ObservationIgnored var closedItems: Set<SidebarItemID> = []
    /// Favorites' pages: items that live only in memory, never in the sidebar.
    @ObservationIgnored var favoriteSessions: [SidebarItemID: FavoriteID] = [:]
    @ObservationIgnored var knownFavorites: Set<FavoriteID> = []
    @ObservationIgnored var windowState = WindowState()
    @ObservationIgnored var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored let tabDelegate = TabEventHandler()
    @ObservationIgnored let now: () -> Date

    public init(store: BrowserStore, engine: any Engine, engineStorageRoot: URL, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.engine = engine
        self.engineStorageRoot = engineStorageRoot
        self.now = now
        tabDelegate.manager = self
    }

    /// Loads spaces and the saved selection, and starts observing BrowserCore.
    public func start() async {
        do {
            profiles = Dictionary(uniqueKeysWithValues: try await store.profiles().map { ($0.id, $0) })
            spaces = try await store.spaces()
            windowState = try await store.windowState()
            searchTemplate = try await store.setting(SettingKeys.searchTemplate, as: String.self) ?? searchTemplate
            idleUnloadMinutes = try await store.setting(SettingKeys.idleUnloadMinutes, as: Int.self) ?? idleUnloadMinutes
        } catch {
            NSLog("TabManager: failed to load state: \(error)")
        }
        tasks["spaces"] = Task { [weak self, store] in
            do {
                for try await spaces in store.observeSpaces() { self?.spaces = spaces }
            } catch {}
        }
        tasks["profiles"] = Task { [weak self, store] in
            do {
                for try await list in store.observeProfiles() {
                    self?.profiles = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
                }
            } catch {}
        }
        observeFavorites()
        let space = windowState.activeSpaceID.flatMap { id in spaces.first { $0.id == id } } ?? spaces.first
        guard let space else { return }
        let startup = (try? await store.setting(SettingKeys.startup, as: String.self)) ?? StartupBehaviour.restore
        await switchToSpace(space.id, restoringSelection: startup != StartupBehaviour.newTab)
    }

    public func stop() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }

    public var windowStateSnapshot: WindowState { windowState }

    public var activeSpace: Space? { spaces.first { $0.id == activeSpaceID } }

    /// Latest state of the active tab. Views read this, not `activeTab?.state`:
    /// `tabStates` is observed, the engine tab's own state is not.
    public var activeTabState: TabState? { activeItemID.flatMap { tabStates[$0] } }

    public func item(_ id: SidebarItemID) -> SidebarItem? { itemsByID[id] }

    /// The live engine tab of an item, if it has one.
    public func liveTab(for id: SidebarItemID) -> (any EngineTab)? { liveTabs[id] }

    // MARK: Spaces

    /// Shows a space and re-selects the item that was active in it.
    public func switchToSpace(_ id: SpaceID, restoringSelection: Bool = true) async {
        activeSpaceID = id
        windowState.activeSpaceID = id
        do {
            try await refreshContents()
        } catch {
            NSLog("TabManager: cannot read space \(id): \(error)")
        }
        tasks["contents"]?.cancel()
        tasks["contents"] = Task { [weak self, store] in
            do {
                for try await contents in store.observeContents(of: id) { self?.apply(contents, space: id) }
            } catch {}
        }
        // Without a remembered tab, show the space's most recent one (Arc never shows an empty frame
        // for a space with tabs).
        let remembered = await itemToShow(in: id, restoringSelection: restoringSelection)
        guard activeSpaceID == id else { return }  // another switch happened meanwhile
        if let remembered {
            await activate(remembered.id)
        } else {
            show(nil)
        }
        persistWindowState()
    }

    private func refreshContents() async throws {
        guard let space = activeSpaceID else { return }
        apply(try await store.contents(of: space), space: space)
    }

    private func apply(_ newContents: SpaceContents, space: SpaceID) {
        guard space == activeSpaceID else { return }
        contents = newContents
        for item in newContents.flattened where !closedItems.contains(item.id) { itemsByID[item.id] = item }
    }

    // MARK: Activation

    /// Puts an item's page on screen, creating or restoring its engine tab.
    public func activate(_ id: SidebarItemID) async {
        guard let resolved = await resolveItem(id) else { return }
        let item = showInActiveSpace(resolved)
        // A split shows its panes; focus the one focused last, else the first.
        if item.kind == .split {
            let panes = await children(of: item)
            let last = focusedPane[id] ?? windowState.activeItemBySpace[item.spaceID]
            let remembered = last.flatMap { last in panes.first { $0.id == last } }
            if let pane = remembered ?? panes.first { await activate(pane.id) }
            return
        }
        guard item.kind == .tab || item.kind == .note else { return }
        if item.spaceID != activeSpaceID {
            windowState.activeItemBySpace[item.spaceID] = id
            await switchToSpace(item.spaceID)
            return
        }
        // Notes have no engine tab: registry.pageContent shows their editor.
        if item.kind == .tab {
            // A tab moved to a space with another profile reloads in that profile.
            if let live = liveTabs[id], live.profile !== engineProfile(for: item.spaceID) { discardTab(id) }
            let tab = liveTabs[id] ?? makeTab(for: item, hidden: true)
            if tab.state.isUnloaded { tab.restore() }
        }
        show(id)
        if let parent = item.parentID, itemsByID[parent]?.kind == .split { focusedPane[parent] = id }
        lastActivated[id] = now()
        if !isFavoriteSession(id) { store.markActive(id, at: now()) }
        windowState.activeItemBySpace[item.spaceID] = id
        persistWindowState()
    }

    func show(_ id: SidebarItemID?) {
        markVisibleItemsActive()  // the items about to leave the screen were in use until now
        let group = id.map { pageGroup?($0) ?? [$0] } ?? []
        let previous = visibleItemIDs
        activeItemID = id
        activeTab = id.flatMap { liveTabs[$0] }
        for other in group where other != id {
            guard let item = itemsByID[other] else { continue }
            let tab = liveTabs[other] ?? makeTab(for: item, hidden: false)
            if tab.state.isUnloaded { tab.restore() }
            lastActivated[other] = now()
        }
        visibleItemIDs = Set(group)
        for gone in previous.subtracting(visibleItemIDs) { liveTabs[gone]?.setHidden(true) }
        for shown in visibleItemIDs { liveTabs[shown]?.setHidden(false) }
    }

    /// Re-shows the active item's page group after it changed (a pane added or removed).
    public func refreshPageGroup() {
        show(activeItemID)
    }

    /// Tabs and folders directly inside an item, in order.
    func children(of item: SidebarItem) async -> [SidebarItem] {
        ((try? await store.items(in: item.spaceID)) ?? [])
            .filter { $0.parentID == item.id }
            .sorted { $0.sortKey < $1.sortKey }
    }

    func resolveItem(_ id: SidebarItemID) async -> SidebarItem? {
        if let cached = itemsByID[id] { return cached }
        guard let item = try? await store.item(id) else { return nil }
        itemsByID[id] = item
        return item
    }

    @discardableResult
    func makeTab(for item: SidebarItem, hidden: Bool) -> any EngineTab {
        let url = (item.currentURL ?? item.pinnedURL).flatMap(URL.init(string:))
        let tab = engineProfile(for: item.spaceID).makeTab(url: url, options: TabOptions(startsHidden: hidden))
        track(tab, as: item)
        return tab
    }

    /// Makes `tab` the live page of `item`.
    func track(_ tab: any EngineTab, as item: SidebarItem) {
        tab.delegate = tabDelegate
        liveTabs[item.id] = tab
        itemByTab[ObjectIdentifier(tab)] = item.id
        tabStates[item.id] = tab.state
        rememberFavicon(tab.state, previous: nil)  // an adopted tab may already have its icon
        tasks["tab-\(item.id)"] = Task { [weak self, weak tab] in
            guard let stream = tab?.stateUpdates() else { return }
            for await state in stream { self?.tabStateChanged(item.id, state) }
        }
    }

    func engineProfile(for space: SpaceID) -> any EngineProfile {
        let profileID = spaces.first { $0.id == space }?.profileID ?? profiles.keys.first ?? ProfileID("default")
        if let existing = engineProfiles[profileID] { return existing }
        let directory = profiles[profileID]?.storageDir ?? "Default"
        let profile = engine.makeProfile(id: profileID.rawValue,
                                         storageURL: engineStorageRoot.appendingPathComponent(directory))
        engineProfiles[profileID] = profile
        return profile
    }

    // MARK: Opening and closing

    /// Opens a URL in a new tab of the active space (top of Today unless placed).
    @discardableResult
    public func openTab(_ url: URL, placement: Placement<SidebarItemID> = .top, activate: Bool = true) async -> SidebarItemID? {
        guard let space = activeSpaceID else { return nil }
        guard let item = try? await store.createTab(in: space, url: url.absoluteString, placement: placement) else {
            return nil
        }
        itemsByID[item.id] = item
        if activate {
            await self.activate(item.id)
        } else {
            makeTab(for: item, hidden: true)  // background tabs start loading right away
            lastActivated[item.id] = now()
        }
        return item.id
    }

    /// Address-bar input: a URL, a domain or a search. Loads in the active tab,
    /// or in a new tab when `newTab` is set or nothing is selected.
    public func navigate(_ input: String, newTab: Bool = false) async {
        guard let url = AddressInput.url(for: input, searchTemplate: searchTemplate) else { return }
        if newTab || activeTab == nil {
            await openTab(url)
        } else {
            activeTab?.load(url)
        }
    }

    /// Closes an item's page. Today tabs go to the archive; pinned tabs stay in
    /// the sidebar and only lose their engine tab.
    public func close(_ id: SidebarItemID) async {
        let wasActive = id == activeItemID
        let next = wasActive ? neighbour(of: id) : nil
        discardTab(id)
        if let item = await resolveItem(id), item.section == .today, item.kind == .tab {
            await store.flush()
            _ = try? await store.archive(id, reason: .closed)
            itemsByID[id] = nil
            closedItems.insert(id)
        }
        if wasActive {
            if let next {
                await activate(next)
            } else {
                show(nil)
                windowState.activeItemBySpace[activeSpaceID ?? SpaceID("")] = nil
                persistWindowState()
            }
        }
    }

    /// Closes the active tab.
    public func closeActive() async {
        if let id = activeItemID { await close(id) }
    }

    /// Closes and forgets an item's engine tab (the item itself stays).
    func discardTab(_ id: SidebarItemID) {
        guard let tab = liveTabs.removeValue(forKey: id) else { return }
        itemByTab[ObjectIdentifier(tab)] = nil
        tasks.removeValue(forKey: "tab-\(id)")?.cancel()
        tabStates[id] = nil
        recordedVisit[id] = nil
        if activeTab === tab { activeTab = nil }
        tab.close()
    }
}
