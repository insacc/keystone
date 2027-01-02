import BrowserCore
import Foundation

// The browser windows' sessions: opening, focusing and closing them, and who shows which page.
extension TabManager {
    /// A new window's session, showing `space` with nothing selected.
    public func makeSession(showing space: SpaceID?) async -> WindowSession {
        let session = WindowSession(manager: self)
        sessions.append(session)
        if let space { await switchToSpace(space, restoringSelection: false, in: session) }
        return session
    }

    /// The session commands act on (the browser window that was key last).
    public func makeCurrent(_ session: WindowSession) {
        guard isOpen(session), session !== currentSession else { return }
        currentSession = session
    }

    /// Forgets a closed window's session; never the last one. Its tabs stay open, off screen.
    public func removeSession(_ session: WindowSession) {
        guard sessions.count > 1, isOpen(session) else { return }
        markVisibleItemsActive(in: session)
        tasks.removeValue(forKey: contentsTaskKey(session))?.cancel()
        let shown = session.visibleItemIDs
        sessions.removeAll { $0 === session }
        for id in shown where self.session(showing: id) == nil { liveTabs[id]?.setHidden(true) }
        session.activeItemID = nil
        session.activeTab = nil
        session.visibleItemIDs = []
        session.isShownElsewhere = false
        if currentSession === session, let last = sessions.last { currentSession = last }
        if primarySession === session, let first = sessions.first {
            primarySession = first
            persistWindowState()
        }
    }

    /// Closes every page for good (the end of an incognito session). No window is open from
    /// here on, so work still under way cannot load a page again.
    func closeAllPages() {
        hasEnded = true
        stop()
        for id in Array(liveTabs.keys) { discardTab(id) }
        sessions.removeAll()
    }

    /// The session whose window has `id`'s page on screen.
    func session(showing id: SidebarItemID) -> WindowSession? {
        sessions.first { $0.visibleItemIDs.contains(id) }
    }

    /// Whether another window has `id`'s page on screen.
    func isShown(_ id: SidebarItemID, outside session: WindowSession) -> Bool {
        sessions.contains { $0 !== session && $0.visibleItemIDs.contains(id) }
    }

    /// False once the session's window closed, which can happen while a method awaits.
    func isOpen(_ session: WindowSession) -> Bool { sessions.contains { $0 === session } }

    /// Items gone from the sidebar (or from their space): windows other than `session` that
    /// selected one, or remember it for a space, let go of it and show nothing.
    func deselect(_ ids: Set<SidebarItemID>, except session: WindowSession? = nil) {
        for other in sessions where other !== session {
            other.activeItemBySpace = other.activeItemBySpace.filter { !ids.contains($0.value) }
            if let active = other.activeItemID, ids.contains(active) { show(nil, in: other) }
        }
        persistWindowState()
    }

    /// Runs `body` with the per-window properties (`contents`, `activeItemID`…) answering for
    /// `session`. Features' closures (`pageGroup`, `pageContent`) read those, and must see the
    /// window being drawn rather than the focused one.
    func reading<Value>(_ session: WindowSession, _ body: () -> Value) -> Value {
        let outer = readSession
        readSession = session
        defer { readSession = outer }
        return body()
    }

    func contentsTaskKey(_ session: WindowSession) -> String { "contents-\(session.id)" }

    // MARK: Showing spaces and pages in a window

    /// `requested` is an item the user picked: it shows even when another window has its page.
    func switchToSpace(_ id: SpaceID, restoringSelection: Bool, requested: SidebarItemID? = nil,
                       in session: WindowSession) async {
        guard isOpen(session) else { return }
        session.activeSpaceID = id
        do {
            apply(try await store.contents(of: id), space: id, session: session)
        } catch {
            NSLog("TabManager: cannot read space \(id): \(error)")
        }
        // Another switch happened meanwhile, or the window closed.
        guard session.activeSpaceID == id, isOpen(session) else { return }
        tasks[contentsTaskKey(session)]?.cancel()
        tasks[contentsTaskKey(session)] = Task { [weak self, weak session, store] in
            do {
                for try await contents in store.observeContents(of: id) {
                    guard let session else { return }
                    self?.apply(contents, space: id, session: session)
                }
            } catch {}
        }
        // Without a remembered tab, show the space's most recent one (Arc never shows an empty frame
        // for a space with tabs).
        let remembered = await itemToShow(in: id, restoringSelection: restoringSelection, requested: requested,
                                          session: session)
        guard session.activeSpaceID == id else { return }  // another switch happened meanwhile
        if let remembered {
            await activate(remembered.id, in: session)
        } else {
            show(nil, in: session)
        }
        persistWindowState()
    }

    private func apply(_ newContents: SpaceContents, space: SpaceID, session: WindowSession) {
        guard space == session.activeSpaceID else { return }
        session.contents = newContents
        for item in newContents.flattened where !closedItems.contains(item.id) { itemsByID[item.id] = item }
    }

    /// Puts an item (or nothing) on screen in one window. A page is on screen in one window
    /// only: another one showing any of the item's page group keeps its selection, without the page.
    func show(_ id: SidebarItemID?, in session: WindowSession) {
        guard isOpen(session) else { return }
        markVisibleItemsActive(in: session)  // the items about to leave the screen were in use until now
        let group = id.map { id in reading(session) { pageGroup?(id) ?? [id] } } ?? []
        var previous = session.visibleItemIDs
        for other in sessions where other !== session && !other.visibleItemIDs.isDisjoint(with: group) {
            markVisibleItemsActive(in: other)
            previous.formUnion(other.visibleItemIDs)
            other.visibleItemIDs = []
            other.activeTab = nil
            other.isShownElsewhere = true
        }
        session.activeItemID = id
        session.activeTab = id.flatMap { liveTabs[$0] }
        session.isShownElsewhere = false
        for other in group where other != id {
            guard let item = itemsByID[other] else { continue }
            let tab = liveTabs[other] ?? makeTab(for: item, hidden: false)
            if tab.state.isUnloaded { tab.restore() }
            lastActivated[other] = now()
        }
        session.visibleItemIDs = Set(group)
        for gone in previous where self.session(showing: gone) == nil { liveTabs[gone]?.setHidden(true) }
        for shown in session.visibleItemIDs { liveTabs[shown]?.setHidden(false) }
    }

    /// Re-shows the page groups on screen after they changed (a pane added or removed).
    /// The focused window goes first; one whose page is elsewhere does not take it back.
    public func refreshPageGroup() {
        let current = currentSession
        for session in [current] + sessions.filter({ $0 !== current }) where !session.isShownElsewhere {
            show(session.activeItemID, in: session)
        }
    }
}
