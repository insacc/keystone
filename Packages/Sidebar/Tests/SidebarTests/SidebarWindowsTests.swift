import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Sidebar
import SwiftUI
import Testing

@MainActor
private struct Harness {
    let store: BrowserStore
    let shell: Shell
    let actions: SidebarActions
    var tabs: TabManager { shell.tabManager }

    init() async throws {
        store = try BrowserStore.inMemory()
        shell = Shell(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-sidebar-windows"))
        actions = SidebarActions(tabs: shell.tabManager)
        await shell.tabManager.start()
    }

    func open(_ host: String) async throws -> SidebarItemID {
        try #require(await tabs.openTab(URL(string: "https://\(host)/")!))
    }
}

/// Two windows' sidebars: the same rows, each with its own highlight.
@MainActor
@Test func eachSidebarHighlightsItsOwnWindowsTab() async throws {
    let harness = try await Harness()
    let one = try await harness.open("one.test")
    let tabs = harness.tabs
    let first = tabs.currentSession
    let second = await tabs.makeSession(showing: tabs.activeSpaceID)
    let containers = [first, second].map { SidebarContainerView(shell: harness.shell, session: $0) }
    tabs.makeCurrent(second)
    let two = try await harness.open("two.test")
    for _ in 0..<100 where containers.contains(where: { $0.outline.outlineView.numberOfRows != 4 }) {
        try? await Task.sleep(for: .milliseconds(10))
    }
    let active = containers.map { container in
        container.outline.rows.todayRoots.filter { container.outline.isActive($0) }.map(\.itemID)
    }
    #expect(containers.map { $0.outline.outlineView.numberOfRows } == [4, 4])
    #expect(active == [[one], [two]])

    // A favorite is marked in both windows once both selected it.
    let favorite = try #require(await harness.actions.addFavorite(url: URL(string: "https://fav.test/")!))
    await harness.actions.openFavorite(favorite)
    tabs.makeCurrent(first)
    await harness.actions.openFavorite(favorite)
    for session in [first, second] {
        let grid = FavoritesGrid(model: FavoritesModel(), tabs: tabs, actions: harness.actions, session: session)
        #expect(grid.tileState(favorite) == .active)
    }
    #expect(second.isShownElsewhere)
    let headers = [first, second].map { SidebarHeader(tabs: tabs, address: harness.shell.addressBar, session: $0) }
    #expect(headers[0].activeState != nil)
    #expect(headers[1].activeState == nil, "no page here to reload")
    containers.forEach { $0.favorites.stop() }
    tabs.stop()
}

@MainActor
@Test func theLibraryShowsInTheFocusedWindowsSidebarOnly() async throws {
    let harness = try await Harness()
    let library = harness.shell.registry.library
    library.register(LibrarySection(id: "a", title: "A", icon: "star", order: 0) { EmptyView() })
    let tabs = harness.tabs
    let second = await tabs.makeSession(showing: tabs.activeSpaceID)
    let focused = SidebarContainerView(shell: harness.shell)
    let other = SidebarContainerView(shell: harness.shell, session: second)
    library.show("a")
    for _ in 0..<100 where focused.libraryView == nil { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(focused.libraryView != nil)
    #expect(other.libraryView == nil)
    [focused, other].forEach { $0.favorites.stop() }
    tabs.stop()
}

@MainActor
@Test func anotherWindowsSelectionChangingKeepsTheLibraryOpen() async throws {
    let harness = try await Harness()
    let library = harness.shell.registry.library
    library.register(LibrarySection(id: "a", title: "A", icon: "star", order: 0) { EmptyView() })
    let tabs = harness.tabs
    let first = tabs.currentSession
    let second = await tabs.makeSession(showing: tabs.activeSpaceID)
    tabs.makeCurrent(second)
    let tab = try await harness.open("one.test")
    tabs.makeCurrent(first)
    let focused = SidebarContainerView(shell: harness.shell, session: first)
    let other = SidebarContainerView(shell: harness.shell, session: second)
    library.show("a")
    await settle { focused.libraryView != nil && other.outline.rows.entry(for: tab) != nil }
    #expect(second.activeItemID == tab)

    await tabs.close(tab)
    // The observation that drops the row is the one that sees the new selection.
    await settle { other.outline.rows.entry(for: tab) == nil }
    #expect(second.activeItemID == nil)
    #expect(library.isPresented)
    #expect(focused.libraryView != nil)
    [focused, other].forEach { $0.favorites.stop() }
    tabs.stop()
}

/// A drop does not focus the window it lands on.
@MainActor
@Test(arguments: [true, false])
func aLinkDroppedOnABackgroundWindowOpensThere(inAnotherSpace: Bool) async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    let first = tabs.currentSession
    let focusedTab = try await harness.open("focused.test")
    let firstSpace = try #require(first.activeSpaceID)
    let space = inAnotherSpace ? try await harness.store.createSpace(name: "Work").id : firstSpace
    let second = await tabs.makeSession(showing: space)
    tabs.makeCurrent(second)
    let lower = try await harness.open("lower.test")
    let upper = try await harness.open("upper.test")
    tabs.makeCurrent(first)
    let background = SidebarContainerView(shell: harness.shell, session: second)
    let outline = background.outline
    await settle { outline.rows.entry(for: upper) != nil && outline.rows.entry(for: lower) != nil }

    // Between the two tabs: below the divider, the New Tab row and the upper tab.
    let link = try #require(URL(string: "https://dropped.test/"))
    #expect(outline.outlineView(outline.outlineView, acceptDrop: ItemDrag(link: link), item: nil,
                                childIndex: outline.rows.pinnedCount + 3))
    await settle { second.activeItemID != upper }
    let dropped = try #require(second.activeItemID)
    let item = try #require(try await harness.store.item(dropped))
    #expect(item.currentURL == link.absoluteString)
    #expect(item.spaceID == space)
    let today = try await harness.store.contents(of: space).flattened.map(\.id)
    #expect(today == [upper, dropped, lower] + (inAnotherSpace ? [] : [focusedTab]))
    #expect(second.visibleItemIDs == [dropped])
    #expect(tabs.currentSession === first)
    #expect(first.activeSpaceID == firstSpace)
    #expect(first.activeItemID == focusedTab)
    #expect(first.visibleItemIDs == [focusedTab])
    background.favorites.stop()
    tabs.stop()
}

/// Waits (up to two seconds) for observations to catch up.
@MainActor
private func settle(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(condition())
}
