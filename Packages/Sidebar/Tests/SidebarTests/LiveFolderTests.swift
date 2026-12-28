import BrowserCore
import Foundation
@testable import Sidebar
import Testing

@MainActor
@Test func creatingAFolderFillsItInFeedOrder() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let other = try await harness.store.createFolder(in: harness.space, title: "Other")
    let folder = try await harness.create("1", "2", "3")
    let item = try await harness.item(folder)
    #expect(item.title == "Blog" && item.section == .pinned)
    #expect(try await harness.store.contents(of: harness.space).pinned.map(\.id) == [other.id, folder])
    #expect(try await harness.paths(folder) == ["1", "2", "3"])
    #expect(try await harness.children(folder).map(\.title) == ["Post 1", "Post 2", "Post 3"])
    #expect(try await harness.live(folder).lastRefreshedAt == harness.clock)

    // Opening an entry loads its link.
    let child = try await harness.child("2", folder)
    await harness.tabs.activate(child.id)
    #expect(harness.tabs.activeTab?.state.url?.absoluteString == "https://a.test/2")
}

@MainActor
@Test func onlyTheFirst25EntriesAreKept() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    harness.source.set { $0.entries = (1...26).map { ("\($0)", "\($0)") } }
    let folder = try await harness.controller.create(LiveHarness.feed, in: harness.space)
    #expect(try await harness.paths(folder) == (1...25).map(String.init))
}

@MainActor
@Test func aRefreshAddsRemovesReordersAndRetitles() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1", "2", "3", "4")
    let kept = try await harness.child("3", folder)
    try await harness.store.rename(kept.id, to: "Mine")
    try await harness.store.rename(folder, to: "News")
    harness.source.set { $0.entries = [("new", "New"), ("4", "Changed"), ("1", "Post 1"), ("3", "Also changed")] }
    await harness.controller.refresh(folder)
    #expect(try await harness.paths(folder) == ["new", "4", "1", "3"])
    #expect(try await harness.children(folder).map(\.displayTitle) == ["New", "Changed", "Post 1", "Mine"])
    #expect(try await harness.child("3", folder).id == kept.id)
    #expect(try await harness.item(folder).displayTitle == "News")

    harness.source.list()
    await harness.controller.refresh(folder)
    #expect(try await harness.paths(folder).isEmpty)
    #expect(try await harness.live(folder).lastError == nil, "an empty feed is not an error")
}

@MainActor
@Test func anOpenTabStaysUntilItIsClosed() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1", "2")
    let open = try await harness.child("1", folder)
    await harness.tabs.activate(open.id)
    harness.source.list("3", "2")
    await harness.controller.refresh(folder)
    #expect(try await harness.paths(folder) == ["3", "2", "1"], "kept at the bottom")
    await harness.tabs.close(open.id)
    await harness.controller.refresh(folder)
    #expect(try await harness.paths(folder) == ["3", "2"])
}

@MainActor
@Test func aSplitOfEntriesIsLeftAlone() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1", "2", "3")
    let split = try await harness.store.insertItem(
        SidebarItem(spaceID: harness.space, parentID: folder, kind: .split, section: .pinned, sortKey: ""), placement: .top)
    for path in ["1", "2"] {
        try await harness.store.moveItem(try await harness.child(path, folder).id, to: harness.space, section: .pinned,
                                         parent: split.id, placement: .bottom)
    }
    harness.source.list("1", "3")
    await harness.controller.refresh(folder)
    #expect(try await harness.children(split.id).count == 2, "its panes survive")
    #expect(try await harness.paths(folder).sorted() == ["-", "3"], "an entry in a split is not added again")
}

/// Closing a pane or separating a split leaves its tabs in the folder the split was in.
@MainActor
@Test func tabsTheFolderDidNotAddAreLeftAlone() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1", "2")
    let store = harness.store
    let pinned = try await store.createTab(in: harness.space, url: "https://mail.test/", title: "Mail", section: .pinned)
    let today = try await store.createTab(in: harness.space, url: "https://today.test/", title: "Today")
    let sameLink = try await store.createTab(in: harness.space, url: "https://a.test/3", title: "Mine", section: .pinned)
    let split = try await store.insertItem(
        SidebarItem(spaceID: harness.space, parentID: folder, kind: .split, section: .pinned, sortKey: ""), placement: .top)
    let entry = try await harness.child("1", folder)
    let panes = [entry.id, pinned.id, today.id, sameLink.id]
    for parent in [split.id, folder] {
        for pane in panes {
            try await store.moveItem(pane, to: harness.space, section: .pinned, parent: parent, placement: .bottom)
        }
        // While split, and after separating.
        harness.source.list("1", "2", "3")
        await harness.controller.refresh(folder)
    }
    try await store.deleteItem(split.id)
    #expect(try await harness.item(today.id).pinnedURL == nil)

    // The source drops everything, then lists the user's link under another title.
    harness.source.list()
    await harness.controller.refresh(folder)
    #expect(try await harness.children(folder).map(\.id) == [pinned.id, today.id, sameLink.id], "only the entries go")
    harness.source.list("3", "4")
    await harness.controller.refresh(folder)
    #expect(try await harness.children(folder).map(\.title) == ["Post 4", "Mail", "Today", "Mine"])
    #expect(try await harness.live(folder).added.count == 1, "forgets tabs that are gone")

    await harness.controller.dismiss("https://a.test/3", in: folder)
    #expect(try await store.item(sameLink.id) != nil)
}

@MainActor
@Test func aTabDraggedOutBelongsToTheUserEvenIfASplitBringsItBack() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1", "2")
    _ = try await harness.entry(folder)
    let child = try await harness.child("1", folder)
    await harness.outline.actions.move(child, to: DropDestination(section: .pinned, parent: nil, placement: .bottom))
    try await harness.store.moveItem(child.id, to: harness.space, section: .pinned, parent: folder, placement: .bottom)
    harness.source.list("2")
    await harness.controller.refresh(folder)
    #expect(try await harness.paths(folder) == ["2", "1"])
}

@MainActor
@Test func foldersRefreshThirtyMinutesAfterTheLastAttempt() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1")
    let created = harness.clock
    harness.source.list("2")
    harness.clock = created.addingTimeInterval(30 * 60 - 1)
    await harness.controller.refreshDue()
    #expect(harness.source.requests == 1, "not due yet")

    harness.clock = created.addingTimeInterval(30 * 60)
    await harness.controller.refreshDue()
    #expect(try await harness.paths(folder) == ["2"])
    #expect(try await harness.live(folder).lastRefreshedAt == harness.clock)

    // A failing source waits as long as a working one.
    harness.source.set { $0.isOffline = true }
    harness.clock.addTimeInterval(30 * 60)
    await harness.controller.refreshDue()
    harness.clock.addTimeInterval(60)
    await harness.controller.refreshDue()
    #expect(harness.source.requests == 3)
}

@MainActor
@Test func overlappingRefreshesAndCollapsesKeepBothChanges() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1")
    let entry = try await harness.entry(folder)
    harness.source.set { $0.isPaused = true }
    let refresh = Task { await harness.controller.refresh(folder) }
    try await harness.settle { harness.source.requests == 2 }
    await harness.controller.refresh(folder)
    #expect(harness.source.requests == 2, "a second refresh is ignored")
    await harness.outline.actions.setCollapsed(try await harness.item(folder), true)
    harness.source.set { $0.isPaused = false }
    await refresh.value

    let payload = FolderPayload.decode(try await harness.item(folder))
    #expect(payload.collapsed)
    #expect(payload.live?.source == LiveHarness.feed)
    try await harness.settle { entry.isCollapsed }

    // A refresh written between a click and its save must not undo the click.
    var stored = try await harness.item(folder)
    let rows = SidebarRows()
    rows.update(SpaceContents(items: [stored]))
    let row = try #require(rows.entry(for: folder))
    _ = rows.setCollapsed(row, false)
    stored.payload = try JSONText(FolderPayload(collapsed: true, live: LiveFolderPayload(source: LiveHarness.feed, lastError: "x")))
    rows.update(SpaceContents(items: [stored]))
    #expect(!row.isCollapsed)
}

@MainActor
@Test func removedEntriesStayAwayWhileListed() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1", "2")
    let removed = try await harness.child("1", folder)
    await harness.tabs.activate(removed.id)
    await harness.controller.remove(removed)
    #expect(harness.tabs.liveTab(for: removed.id) == nil)
    await harness.controller.refresh(folder)
    #expect(try await harness.paths(folder) == ["2"])

    harness.source.list("2")
    await harness.controller.refresh(folder)
    #expect(try await harness.live(folder).dismissed.isEmpty, "forgotten once the source drops it")
}

@MainActor
@Test func aTabDraggedOutStaysAndIsNotAddedAgain() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1", "2")
    _ = try await harness.entry(folder)
    let child = try await harness.child("1", folder)
    await harness.outline.actions.move(child, to: DropDestination(section: .pinned, parent: nil, placement: .bottom))
    await harness.controller.refresh(folder)
    #expect(try await harness.paths(folder) == ["2"])
    let moved = try await harness.item(child.id)
    #expect(moved.parentID == nil && moved.section == .pinned && moved.pinnedURL == "https://a.test/1")
}

@MainActor
@Test func deletingAFolderDuringARefreshEndsIt() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1")
    harness.source.set { $0.isPaused = true }
    let refresh = Task { await harness.controller.refresh(folder) }
    try await harness.settle { harness.source.requests == 2 }
    await harness.outline.actions.close(try await harness.item(folder))
    harness.source.set { $0.isPaused = false }
    await refresh.value
    #expect(try await harness.store.items(in: harness.space).isEmpty)
}
