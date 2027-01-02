import AppKit
import BrowserCore
import DesignSystem
import EngineKit
import Observation

/// Connects BrowserCore's sidebar items to live engine tabs.
///
/// - Engine tabs are created lazily, the first time an item is activated (or
///   when a page opens a background tab).
/// - Tabs idle for `idleUnloadMinutes` (and silent) are unloaded; they come back
///   on activation.
/// - Tab URL, title and favicon flow back into BrowserCore; visits into history.
/// - Every browser window has a `WindowSession` (its space and selection). The
///   per-window properties here answer for `currentSession`, the focused window's.
@MainActor
@Observable
public final class TabManager {
    public let store: BrowserStore
    @ObservationIgnored let engine: any Engine
    @ObservationIgnored let engineStorageRoot: URL
    /// Pages run in a profile that lives in memory, and no history is kept.
    public let isIncognito: Bool
    /// The icons of this manager's pages; an incognito one's never reach the disk.
    public let favicons: FaviconCache

    public private(set) var spaces: [Space] = []
    /// One per browser window, oldest first; empty only after `closeAllPages()`.
    public internal(set) var sessions: [WindowSession]
    /// The browser window that was key last: commands act on it.
    public internal(set) var currentSession: WindowSession
    /// The window whose space, selection and geometry are saved.
    public internal(set) var primarySession: WindowSession
    /// Set while a feature's closure runs for a window; see `reading(_:_:)`.
    @ObservationIgnored var readSession: WindowSession?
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
    /// `closeAllPages()` ran: nothing may load from here on.
    @ObservationIgnored var hasEnded = false
    @ObservationIgnored let tabDelegate = TabEventHandler()
    @ObservationIgnored let now: () -> Date

    public init(store: BrowserStore, engine: any Engine, engineStorageRoot: URL, isIncognito: Bool = false,
                now: @escaping () -> Date = Date.init) {
        self.store = store
        self.engine = engine
        self.engineStorageRoot = engineStorageRoot
        self.isIncognito = isIncognito
        favicons = isIncognito ? .inMemory() : .shared
        // Incognito tabs last as long as their session.
        archivesStaleTabsAutomatically = !isIncognito
        self.now = now
        let session = WindowSession()
        sessions = [session]
        currentSession = session
        primarySession = session
        session.manager = self
        tabDelegate.manager = self
    }

    /// Loads spaces and the saved selection, and starts observing BrowserCore.
    public func start() async {
        do {
            profiles = Dictionary(uniqueKeysWithValues: try await store.profiles().map { ($0.id, $0) })
            spaces = try await store.spaces()
            windowState = try await store.windowState()
            primarySession.activeItemBySpace = windowState.activeItemBySpace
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
        await switchToSpace(space.id, restoringSelection: startup != StartupBehaviour.newTab, in: primarySession)
    }

    public func stop() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }

    public var windowStateSnapshot: WindowState { windowState }

    // MARK: The focused window

    private var selection: WindowSession { readSession ?? currentSession }

    public var activeSpaceID: SpaceID? { selection.activeSpaceID }
    /// The active space's sidebar.
    public var contents: SpaceContents { selection.contents }
    public var activeItemID: SidebarItemID? { selection.activeItemID }
    /// The tab on screen (nil: nothing selected).
    public var activeTab: (any EngineTab)? { selection.activeTab }
    /// Items whose pages are on screen (the active one and its page group).
    public var visibleItemIDs: Set<SidebarItemID> { selection.visibleItemIDs }
    public var activeSpace: Space? { selection.activeSpace }
    /// Latest state of the active tab (observed, unlike `activeTab?.state`).
    public var activeTabState: TabState? { selection.activeTabState }

    public func item(_ id: SidebarItemID) -> SidebarItem? { itemsByID[id] }

    /// The live engine tab of an item, if it has one.
    public func liveTab(for id: SidebarItemID) -> (any EngineTab)? { liveTabs[id] }

    // MARK: Spaces

    /// Shows a space and re-selects the item that was active in it.
    public func switchToSpace(_ id: SpaceID, restoringSelection: Bool = true) async {
        await switchToSpace(id, restoringSelection: restoringSelection, in: currentSession)
    }

    // MARK: Activation

    /// Puts an item's page on screen, creating or restoring its engine tab.
    public func activate(_ id: SidebarItemID) async {
        await activate(id, in: currentSession)
    }

    /// Shows an item in one window, focused or not. A page on screen in another window moves here.
    public func activate(_ id: SidebarItemID, in session: WindowSession) async {
        guard let resolved = await resolveItem(id) else { return }
        let item = showInActiveSpace(resolved, in: session)
        // A split shows its panes; focus the one focused last, else the first.
        if item.kind == .split {
            let panes = await children(of: item)
            let last = focusedPane[id] ?? session.activeItemBySpace[item.spaceID]
            let remembered = last.flatMap { last in panes.first { $0.id == last } }
            if let pane = remembered ?? panes.first { await activate(pane.id, in: session) }
            return
        }
        guard item.kind == .tab || item.kind == .note else { return }
        if item.spaceID != session.activeSpaceID {
            session.activeItemBySpace[item.spaceID] = id
            await switchToSpace(item.spaceID, restoringSelection: true, requested: id, in: session)
            return
        }
        guard isOpen(session) else { return }
        // Notes have no engine tab: registry.pageContent shows their editor.
        if item.kind == .tab { loadTab(for: item) }
        show(id, in: session)
        if let parent = item.parentID, itemsByID[parent]?.kind == .split { focusedPane[parent] = id }
        lastActivated[id] = now()
        if !isFavoriteSession(id) { store.markActive(id, at: now()) }
        session.activeItemBySpace[item.spaceID] = id
        persistWindowState()
    }

    /// Creates or restores an item's engine tab, off screen.
    private func loadTab(for item: SidebarItem) {
        // A tab moved to a space with another profile reloads in that profile.
        if let live = liveTabs[item.id], live.profile !== engineProfile(for: item.spaceID) { discardTab(item.id) }
        let tab = liveTabs[item.id] ?? makeTab(for: item, hidden: true)
        if tab.state.isUnloaded { tab.restore() }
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
        let profile: any EngineProfile
        if isIncognito {
            profile = engine.makeIncognitoProfile(id: profileID.rawValue)
        } else {
            let directory = profiles[profileID]?.storageDir ?? "Default"
            profile = engine.makeProfile(id: profileID.rawValue,
                                         storageURL: engineStorageRoot.appendingPathComponent(directory))
        }
        engineProfiles[profileID] = profile
        return profile
    }

    // MARK: Opening and closing

    /// Opens a URL in a new tab of the active space (top of Today unless placed).
    @discardableResult
    public func openTab(_ url: URL, placement: Placement<SidebarItemID> = .top, activate: Bool = true) async -> SidebarItemID? {
        await openTab(url, placement: placement, activate: activate, in: currentSession)
    }

    @discardableResult
    func openTab(_ url: URL, placement: Placement<SidebarItemID>, activate: Bool,
                 in session: WindowSession) async -> SidebarItemID? {
        guard let space = session.activeSpaceID else { return nil }
        guard let item = try? await store.createTab(in: space, url: url.absoluteString, placement: placement) else {
            return nil
        }
        itemsByID[item.id] = item
        guard !hasEnded else { return nil }  // the incognito session ended while the store was writing
        if activate {
            await self.activate(item.id, in: session)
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
        let session = currentSession
        let wasActive = id == session.activeItemID
        let next = wasActive ? neighbour(of: id, in: session) : nil
        deselect([id], except: session)
        discardTab(id)
        if let item = await resolveItem(id), item.section == .today, item.kind == .tab {
            await store.flush()
            _ = try? await store.archive(id, reason: .closed)
            itemsByID[id] = nil
            closedItems.insert(id)
        }
        if wasActive {
            if let next {
                await activate(next, in: session)
            } else {
                show(nil, in: session)
                session.activeItemBySpace[session.activeSpaceID ?? SpaceID("")] = nil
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
        for session in sessions where session.activeTab === tab { session.activeTab = nil }
        tab.close()
    }
}
