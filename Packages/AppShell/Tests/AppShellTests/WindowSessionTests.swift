@testable import AppShell
import BrowserCore
import EngineKit
import Foundation
import Testing

/// Window A (`first`, focused) and window B (`second`) on one TabManager.
@MainActor
private struct TwoWindows {
    let harness: TabManagerHarness
    let first: WindowSession
    let second: WindowSession
    let home: SpaceID
    var tabs: TabManager { harness.tabs }
    var store: BrowserStore { harness.store }

    init() async throws {
        harness = try TabManagerHarness()
        await harness.tabs.start()
        first = harness.tabs.currentSession
        home = try #require(harness.tabs.activeSpaceID)
        second = await harness.tabs.makeSession(showing: home)
    }

    /// Opens a tab in a window, focusing it.
    func open(_ url: URL, in session: WindowSession) async throws -> SidebarItemID {
        tabs.makeCurrent(session)
        return try #require(await tabs.openTab(url))
    }

    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func today(_ session: WindowSession) -> [SidebarItemID] { session.contents.today.map(\.item.id) }
    func pinned(_ session: WindowSession) -> [SidebarItemID] { session.contents.pinned.map(\.item.id) }
}

@MainActor
@Test func aNewSessionShowsTheSpaceWithNothingSelected() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let tab = try #require(await harness.tabs.openTab(siteA))
    let first = harness.tabs.currentSession
    let second = await harness.tabs.makeSession(showing: harness.tabs.activeSpaceID)
    #expect(second.activeSpaceID == first.activeSpaceID)
    #expect(second.contents.today.map(\.item.id) == [tab])
    #expect(second.activeItemID == nil)
    #expect(harness.tabs.currentSession === first, "focus moves only with makeCurrent")
    #expect(first.activeItemID == tab)
    #expect(harness.fake(tab)?.isHidden == false)
    harness.tabs.stop()
}

@MainActor
@Test func sidebarChangesReachEveryWindow() async throws {
    let windows = try await TwoWindows()
    let (tabs, store, first, second) = (windows.tabs, windows.store, windows.first, windows.second)
    let kept = try await windows.open(siteB, in: second)
    let one = try await windows.open(siteA, in: first)
    let two = try await windows.open(siteC, in: first)
    await windows.waitFor { windows.today(second) == [two, one, kept] }
    #expect(windows.today(second) == [two, one, kept])
    #expect(second.activeItemID == kept, "opening a tab in A leaves B's selection")

    try await store.pin(one)
    await windows.waitFor { windows.pinned(second) == [one] && windows.today(second) == [two, kept] }
    #expect(windows.pinned(second) == [one])
    #expect(windows.today(second) == [two, kept])

    // Reordering, and moving into a folder.
    try await store.moveItem(kept, to: windows.home, section: .today, placement: .top)
    let folder = try await store.createFolder(in: windows.home, title: "F", section: .pinned, parent: nil, placement: .top)
    try await store.moveItem(one, to: windows.home, section: .pinned, parent: folder.id, placement: .bottom)
    await windows.waitFor { second.contents == first.contents && windows.pinned(second) == [folder.id] }
    #expect(windows.today(second) == [kept, two])
    #expect(second.contents.flattened.first { $0.id == one }?.parentID == folder.id)
    #expect(second.contents == first.contents)

    // Closing in B, and moving to another space from A.
    tabs.makeCurrent(second)
    await tabs.close(two)
    await windows.waitFor { windows.today(first) == [kept] }
    #expect(windows.today(first) == [kept])
    let work = try await store.createSpace(name: "Work")
    tabs.makeCurrent(first)
    await tabs.moveToSpace(kept, work.id)
    await windows.waitFor { windows.today(first).isEmpty && windows.today(second).isEmpty }
    #expect(windows.today(first).isEmpty)
    #expect(windows.today(second).isEmpty)
    #expect(second.activeItemID == nil, "B was showing the moved tab")
    tabs.stop()
}

@MainActor
@Test func aPageMovesToTheWindowThatSelectsItAndBack() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let tab = try await windows.open(siteA, in: first)

    tabs.makeCurrent(second)
    await tabs.activate(tab)
    #expect(second.activeTab === tabs.liveTab(for: tab))
    #expect(second.visibleItemIDs == [tab])
    #expect(first.isShownElsewhere)
    #expect(first.activeItemID == tab, "A's row stays highlighted")
    #expect(first.activeTab == nil)
    #expect(windows.harness.fake(tab)?.isHidden == false)

    // A redraw of A's page group must not take the page back.
    tabs.makeCurrent(first)
    tabs.refreshPageGroup()
    #expect(first.isShownElsewhere)
    #expect(second.visibleItemIDs == [tab])

    await tabs.activate(tab)
    #expect(!first.isShownElsewhere)
    #expect(first.activeTab === tabs.liveTab(for: tab))
    #expect(second.isShownElsewhere)
    tabs.stop()
}

@MainActor
@Test func aSplitMovesBetweenWindowsAsAWhole() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let left = try await windows.open(siteA, in: first)
    let right = try await windows.open(siteB, in: first)
    tabs.pageGroup = { [left, right].contains($0) ? [left, right] : [$0] }
    tabs.refreshPageGroup()
    #expect(first.visibleItemIDs == [left, right])
    tabs.makeCurrent(second)
    await tabs.activate(left)
    #expect(second.visibleItemIDs == [left, right])
    #expect(first.visibleItemIDs.isEmpty)
    #expect(first.isShownElsewhere)

    // Taken back after the split broke up: the pane left behind goes off screen.
    tabs.pageGroup = nil
    tabs.makeCurrent(first)
    await tabs.activate(left)
    #expect(first.visibleItemIDs == [left])
    #expect(windows.harness.fake(left)?.isHidden == false)
    #expect(windows.harness.fake(right)?.isHidden == true)
    tabs.stop()
}

/// `pageGroup` reads the per-window properties: they must answer for the window being shown.
@MainActor
@Test func pageGroupsReadTheirOwnWindow() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let work = try await windows.store.createSpace(name: "Work")
    await tabs.switchToSpace(work.id, restoringSelection: false, in: second)
    var spaces: [SpaceID?] = []
    tabs.pageGroup = { [weak tabs] id in
        spaces.append(tabs?.activeSpaceID)
        return [id]
    }
    await tabs.openTab(siteA, placement: .top, activate: true, in: second)
    #expect(tabs.currentSession === first)
    #expect(spaces == [work.id])
    #expect(tabs.activeSpaceID == windows.home, "restored after the call")
    tabs.stop()
}

@MainActor
@Test func closingATabClearsItInEveryWindow() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let tab = try await windows.open(siteA, in: second)
    _ = try await windows.open(siteB, in: first)
    await tabs.activate(tab)
    #expect(second.isShownElsewhere)
    await tabs.close(tab)
    #expect(second.activeItemID == nil)
    #expect(!second.isShownElsewhere)
    await windows.waitFor { !windows.today(first).contains(tab) && !windows.today(second).contains(tab) }
    #expect(!windows.today(first).contains(tab))
    #expect(!windows.today(second).contains(tab))
    tabs.stop()
}

/// ⌘W in one window selects a neighbour, but never one another window is showing.
@MainActor
@Test func closingATabNeverTakesAnotherWindowsPage() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let far = try await windows.open(siteC, in: first)
    let shown = try await windows.open(siteA, in: first)
    let closed = try await windows.open(siteB, in: second)
    await windows.waitFor { windows.today(second) == [closed, shown, far] }
    await tabs.closeActive()
    #expect(second.activeItemID == far, "`shown` is next in the list but on screen in A")
    #expect(first.activeItemID == shown)
    #expect(first.activeTab === tabs.liveTab(for: shown))
    await tabs.closeActive()
    #expect(second.activeItemID == nil)
    #expect(!first.isShownElsewhere)
    tabs.stop()
}

@MainActor
@Test func switchingSpaceLeavesOtherWindowsAndTheirPagesAlone() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let work = try await windows.store.createSpace(name: "Work")
    let shown = try await windows.open(siteA, in: first)

    tabs.makeCurrent(second)
    await tabs.switchToSpace(work.id)
    #expect(second.activeSpaceID == work.id)
    #expect(first.activeSpaceID == windows.home)
    #expect(first.activeItemID == shown)
    await windows.waitFor { windows.today(first) == [shown] }
    #expect(windows.today(first) == [shown])

    // Back to the space whose only (and most recent) tab is on screen in A: nothing.
    await tabs.switchToSpace(windows.home)
    #expect(second.activeItemID == nil)
    #expect(first.activeTab === tabs.liveTab(for: shown))

    // With another tab there, that one.
    let other = try #require(await tabs.openTab(siteB, activate: false))
    await tabs.switchToSpace(work.id)
    await tabs.switchToSpace(windows.home)
    #expect(second.activeItemID == other)
    #expect(!first.isShownElsewhere)
    tabs.stop()
}

/// Picking a tab of another space moves its page, unlike merely switching to that space.
@MainActor
@Test func activatingATabInAnotherSpaceTakesItsPage() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let work = try await windows.store.createSpace(name: "Work")
    let shown = try await windows.open(siteA, in: first)
    _ = try #require(await tabs.openTab(siteB, activate: false))
    tabs.makeCurrent(second)
    await tabs.switchToSpace(work.id)
    await tabs.activate(shown)
    #expect(second.activeSpaceID == windows.home)
    #expect(second.activeItemID == shown)
    #expect(first.isShownElsewhere)
    tabs.stop()
}

@MainActor
@Test func aFavoriteMovesBetweenWindows() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let favorite = try await windows.store.addFavorite(url: siteA.absoluteString, title: "A", faviconURL: nil,
                                                       placement: .bottom)
    let page = try #require(await tabs.openFavorite(favorite))
    #expect(first.activeItemID == page)
    tabs.makeCurrent(second)
    #expect(await tabs.openFavorite(favorite) == page)
    #expect(second.activeTab === tabs.liveTab(for: page))
    #expect(first.isShownElsewhere)
    #expect(first.activeItemID == page)

    try await windows.store.removeFavorite(favorite.id)
    await windows.waitFor { first.activeItemID == nil && second.activeItemID == nil }
    #expect(first.activeItemID == nil)
    #expect(second.activeItemID == nil)
    tabs.stop()
}

@MainActor
@Test func makingAFavoriteInOneWindowClearsTheOther() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let tab = try await windows.open(siteA, in: second)
    let live = tabs.liveTab(for: tab)
    tabs.makeCurrent(first)
    let favorite = try #require(await tabs.moveToFavorites(tab))
    #expect(second.activeItemID == nil)
    #expect(second.visibleItemIDs.isEmpty)
    let page = try #require(tabs.favoriteSessionID(for: favorite.id))
    #expect(tabs.liveTab(for: page) === live, "the page itself is kept")
    #expect(windows.harness.fake(page)?.isHidden == true)
    tabs.stop()
}

@MainActor
@Test func linksOpenInTheOpenersWindow() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let opener = try await windows.open(siteA, in: second)
    let shown = try await windows.open(siteB, in: first)
    let page = try #require(tabs.liveTab(for: opener))
    await tabs.openRequested(siteC, from: page, disposition: .foreground)
    #expect(second.activeTab?.state.url == siteC)
    #expect(first.activeItemID == shown)
    #expect(tabs.currentSession === first)
    tabs.stop()
}

@MainActor
@Test func deletingASpaceMovesEveryWindowShowingIt() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let work = try await windows.store.createSpace(name: "Work")
    await tabs.switchToSpace(work.id, restoringSelection: true, in: first)
    await tabs.switchToSpace(work.id, restoringSelection: true, in: second)
    _ = try await windows.open(siteA, in: first)
    try await tabs.deleteSpace(work.id, archivingInto: windows.home)
    #expect(first.activeSpaceID == windows.home)
    #expect(second.activeSpaceID == windows.home)
    tabs.stop()
}

@MainActor
@Test func housekeepingSparesTabsInEveryWindow() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let idle = try await windows.open(siteC, in: second)
    let inSecond = try await windows.open(siteA, in: second)
    let inFirst = try await windows.open(siteB, in: first)
    windows.harness.clock.advance(minutes: 60 * 48)
    #expect(tabs.unloadIdleTabs() == [idle])
    await windows.store.flush()
    await tabs.archiveStaleTabs()
    #expect(tabs.liveTab(for: inSecond) != nil)
    #expect(tabs.liveTab(for: inFirst) != nil)
    #expect(tabs.liveTab(for: idle) == nil)
    tabs.stop()
}

@MainActor
@Test func closingAWindowKeepsItsTabsAndTheOtherWindow() async throws {
    let windows = try await TwoWindows()
    let (tabs, first, second) = (windows.tabs, windows.first, windows.second)
    let inFirst = try await windows.open(siteA, in: first)
    let inSecond = try await windows.open(siteB, in: second)
    tabs.removeSession(second)
    #expect(tabs.sessions.count == 1)
    #expect(tabs.currentSession === first)
    #expect(first.activeItemID == inFirst)
    #expect(windows.harness.fake(inSecond)?.isHidden == true)
    #expect(tabs.liveTab(for: inSecond) != nil)

    // Work still under way for the closed window touches nothing.
    await tabs.activate(inFirst, in: second)
    #expect(first.activeTab === tabs.liveTab(for: inFirst))
    #expect(!first.isShownElsewhere)
    tabs.removeSession(first)
    #expect(tabs.sessions.count == 1, "never the last one")
    tabs.stop()
}

@MainActor
@Test func onlyThePrimaryWindowIsSavedAndTheNextOneTakesOver() async throws {
    let windows = try await TwoWindows()
    let (tabs, store, first, second) = (windows.tabs, windows.store, windows.first, windows.second)
    let work = try await store.createSpace(name: "Work")
    let inFirst = try await windows.open(siteA, in: first)
    await tabs.switchToSpace(work.id, restoringSelection: true, in: second)
    let inSecond = try await windows.open(siteB, in: second)
    await tabs.saveNow()
    var state = try await store.windowState()
    #expect(state.activeSpaceID == windows.home)
    #expect(state.activeItemBySpace == [windows.home: inFirst])

    tabs.removeSession(first)
    #expect(tabs.primarySession === second)
    await tabs.saveNow()
    state = try await store.windowState()
    #expect(state.activeSpaceID == work.id)
    #expect(state.activeItemBySpace[work.id] == inSecond)
    tabs.stop()
}
