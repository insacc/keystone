import AppKit
import AppShell
import BrowserCore
import EngineKit
@testable import Sidebar
import Testing

@MainActor
private struct Harness {
    let store: BrowserStore
    let engine = FakeEngine()
    let shell: Shell
    let actions: SidebarActions
    var tabs: TabManager { shell.tabManager }

    init(store: BrowserStore? = nil) async throws {
        self.store = try store ?? BrowserStore.inMemory()
        shell = Shell(store: self.store, engine: engine, engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-sidebar"))
        actions = SidebarActions(tabs: shell.tabManager)
        await shell.tabManager.start()
    }

    var space: SpaceID { tabs.activeSpaceID! }

    func contents() async throws -> SpaceContents { try await store.contents(of: space) }

    func open(_ host: String) async -> SidebarItemID? {
        await tabs.openTab(URL(string: "https://\(host)/")!)
    }

    func item(_ id: SidebarItemID?) async throws -> SidebarItem {
        let id = try #require(id)
        return try #require(try await store.item(id))
    }
}

@MainActor
@Test func draggingIntoPinnedPinsAndBackOutUnpins() async throws {
    let harness = try await Harness()
    let id = await harness.open("a.test")
    var item = try await harness.item(id)
    await harness.actions.move(item, to: DropDestination(section: .pinned, parent: nil, placement: .bottom))
    item = try await harness.item(id)
    #expect(item.section == .pinned)
    #expect(item.pinnedURL == "https://a.test/")

    await harness.actions.move(item, to: DropDestination(section: .today, parent: nil, placement: .top))
    item = try await harness.item(id)
    #expect(item.section == .today)
    #expect(item.pinnedURL == nil)
    harness.tabs.stop()
}

@MainActor
@Test func nestedFoldersHoldTabsAndRejectCycles() async throws {
    let harness = try await Harness()
    let outer = try #require(await harness.actions.newFolder(in: harness.space))
    let inner = try #require(await harness.actions.newFolder(in: harness.space, parent: outer))
    let tab = await harness.open("b.test")
    await harness.actions.move(try await harness.item(tab),
                               to: DropDestination(section: .pinned, parent: inner, placement: .bottom))

    let contents = try await harness.contents()
    let outerNode = try #require(contents.pinned.first { $0.item.id == outer })
    #expect(outerNode.children.map(\.item.id) == [inner])
    #expect(outerNode.children.first?.children.map(\.item.id) == [try #require(tab)])
    #expect(try await harness.item(tab).pinnedURL == "https://b.test/")

    // The outer folder into its own child: refused by the store, nothing changes.
    await harness.actions.move(try await harness.item(outer),
                               to: DropDestination(section: .pinned, parent: inner, placement: .bottom))
    #expect(try await harness.item(outer).parentID == nil)

    // Out of the folder to the top of Pinned.
    await harness.actions.move(try await harness.item(tab),
                               to: DropDestination(section: .pinned, parent: nil, placement: .before(outer)))
    #expect(try await harness.contents().pinned.map(\.item.id) == [tab, outer])
    harness.tabs.stop()
}

@MainActor
@Test func reorderingWithinTodayRewritesOneRow() async throws {
    let harness = try await Harness()
    let first = await harness.open("1.test")
    let second = await harness.open("2.test")
    let third = await harness.open("3.test")
    #expect(try await harness.contents().today.map(\.item.id) == [third, second, first], "newest first")
    await harness.actions.move(try await harness.item(first),
                               to: DropDestination(section: .today, parent: nil, placement: .before(try #require(third))))
    #expect(try await harness.contents().today.map(\.item.id) == [first, third, second])
    harness.tabs.stop()
}

@MainActor
@Test func favoritesRenamesDuplicatesAndCopies() async throws {
    let harness = try await Harness()
    let id = await harness.open("github.com")
    let item = try await harness.item(id)
    let favorite = try #require(await harness.actions.addFavorite(item))
    #expect(favorite.url == "https://github.com/")
    let dropped = try #require(await harness.actions.addFavorite(url: URL(string: "https://news.ycombinator.com/")!,
                                                                before: favorite.id))
    #expect(try await harness.store.favorites().map(\.id) == [dropped.id, favorite.id])

    await harness.actions.rename(item.id, to: "  Code  ")
    #expect(try await harness.item(id).displayTitle == "Code")
    await harness.actions.rename(item.id, to: "")
    #expect(try await harness.item(id).titleOverride == nil)

    let copy = try #require(await harness.actions.duplicate(item))
    #expect(try await harness.contents().today.map(\.item.id) == [id, copy])
    #expect(harness.tabs.activeItemID == copy)

    await harness.actions.openFavorite(favorite)
    #expect(harness.tabs.activeItemID == harness.tabs.favoriteSessionID(for: favorite.id), "favorite shows its own page")
    #expect(try await harness.contents().today.map(\.item.id) == [id, copy], "the tab list stays as it is")
    harness.tabs.stop()
}

@MainActor
@Test func favoriteTilesFollowTheirPage() async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    let favorite = try #require(await harness.actions.addFavorite(url: URL(string: "https://mail.test/")!))
    let grid = FavoritesGrid(model: FavoritesModel(), tabs: tabs, actions: harness.actions)
    #expect(grid.tileState(favorite) == .idle)

    await harness.actions.openFavorite(favorite)
    #expect(grid.tileState(favorite) == .active)
    _ = await harness.open("other.test")
    #expect(grid.tileState(favorite) == .loaded)

    // The page calls window.close() while on screen: no highlight and no dot.
    await harness.actions.openFavorite(favorite)
    let session = try #require(tabs.favoriteSessionID(for: favorite.id))
    try #require(tabs.liveTab(for: session)).close()
    #expect(tabs.activeItemID == session)
    #expect(grid.tileState(favorite) == .idle)

    await harness.actions.openFavorite(favorite)
    #expect(grid.tileState(favorite) == .active)
    tabs.stop()
}

@MainActor
@Test func clearTodayArchivesEveryTodayTab() async throws {
    let harness = try await Harness()
    let pinnedID = await harness.open("keep.test")
    await harness.actions.togglePinned(try await harness.item(pinnedID))
    _ = await harness.open("x.test")
    _ = await harness.open("y.test")
    let ids = try await harness.contents().today.map(\.item.id)
    #expect(ids.count == 2)
    await harness.actions.clearToday(ids)
    let contents = try await harness.contents()
    #expect(contents.today.isEmpty)
    #expect(contents.pinned.map(\.item.id) == [pinnedID])
    #expect(try await harness.store.archiveEntries().count == 2)
    harness.tabs.stop()
}

@MainActor
@Test func pinnedTabsResetToTheirPinnedURL() async throws {
    let harness = try await Harness()
    let id = try #require(await harness.open("home.test"))
    await harness.actions.togglePinned(try await harness.item(id))
    let tab = try #require(harness.tabs.liveTab(for: id) as? FakeTab)
    tab.load(URL(string: "https://elsewhere.test/")!)
    await harness.actions.resetToPinnedURL(try await harness.item(id))
    #expect(tab.state.url?.absoluteString == "https://home.test/")

    // Closing a pinned tab unloads it but keeps it.
    await harness.tabs.close(id)
    #expect(try await harness.item(id).section == .pinned)
    #expect(harness.tabs.liveTab(for: id) == nil)
    harness.tabs.stop()
}

@MainActor
@Test func mutingAndMovingToAnotherSpace() async throws {
    let harness = try await Harness()
    let id = try #require(await harness.open("music.test"))
    let tab = try #require(harness.tabs.liveTab(for: id) as? FakeTab)
    tab.simulateMedia(audible: true, videoPlaying: false)
    harness.actions.toggleMute(id)
    #expect(tab.state.isMuted)

    let work = try await harness.store.createSpace(name: "Work")
    await harness.actions.moveToSpace(try await harness.item(id), work.id)
    #expect(try await harness.item(id).spaceID == work.id)
    harness.tabs.stop()
}

@MainActor
@Test func folderCollapseIsRemembered() async throws {
    let harness = try await Harness()
    let folder = try #require(await harness.actions.newFolder(in: harness.space))
    await harness.actions.setCollapsed(try await harness.item(folder), true)
    #expect(FolderPayload.decode(try await harness.item(folder)).collapsed)
    await harness.actions.setCollapsed(try await harness.item(folder), false)
    #expect(!FolderPayload.decode(try await harness.item(folder)).collapsed)
    harness.tabs.stop()
}

@MainActor
@Test func sidebarStateSurvivesARestart() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("keystone.sqlite")

    var folder: SidebarItemID?
    var tab: SidebarItemID?
    do {
        let harness = try await Harness(store: BrowserStore.open(at: url))
        folder = await harness.actions.newFolder(in: harness.space)
        await harness.actions.rename(try #require(folder), to: "Reading")
        tab = await harness.open("blog.test")
        await harness.actions.move(try await harness.item(tab),
                                   to: DropDestination(section: .pinned, parent: folder, placement: .bottom))
        _ = await harness.actions.addFavorite(try await harness.item(tab))
        await harness.tabs.saveNow()
        harness.tabs.stop()
    }
    let harness = try await Harness(store: BrowserStore.open(at: url))
    let pinned = try await harness.contents().pinned
    #expect(pinned.first?.item.displayTitle == "Reading")
    #expect(pinned.first?.children.map(\.item.id) == [try #require(tab)])
    #expect(try await harness.store.favorites().map(\.url) == ["https://blog.test/"])
    #expect(folder != nil)
    harness.tabs.stop()
}

@MainActor
@Test func containerShowsTheSpaceInTheOutline() async throws {
    let harness = try await Harness()
    _ = await harness.open("one.test")
    _ = await harness.open("two.test")
    let container = SidebarContainerView(shell: harness.shell)
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(50))
    let outline = container.outline.outlineView
    // divider, "+ New Tab", two Today tabs.
    #expect(outline.numberOfRows == 4)
    #expect((outline.item(atRow: 2) as? SidebarEntry)?.itemID == harness.tabs.activeItemID)
    container.favorites.stop()
    harness.tabs.stop()
}

@Test func favoriteMonogramsSkipPunctuation() {
    #expect(FavoriteTile.monogram(title: "(8) YouTube", url: "https://www.youtube.com/") == "Y")
    #expect(FavoriteTile.monogram(title: "[99+] Inbox", url: "https://mail.google.com/") == "I")
    #expect(FavoriteTile.monogram(title: "(3)", url: "https://x.com/") == "3")
    #expect(FavoriteTile.monogram(title: "[PR] Fix", url: "https://github.com/") == "P")
    #expect(FavoriteTile.monogram(title: "asana", url: "https://app.asana.com/") == "A")
    #expect(FavoriteTile.monogram(title: "", url: "https://www.youtube.com/") == "Y")
    #expect(FavoriteTile.monogram(title: "🎉 ()", url: "about:blank") == nil)
}

@MainActor
@Test func liveFaviconURLsAreSavedOntoFavorites() async throws {
    let harness = try await Harness()
    let favorite = try #require(await harness.actions.addFavorite(url: URL(string: "https://app.asana.com/")!))
    #expect(favorite.faviconURL == nil)
    let icon = "https://app.asana.com/icon.png"
    await harness.actions.rememberFavicons([favorite.id: icon], of: [favorite])
    let saved = try #require(try await harness.store.favorites().first)
    #expect(saved.faviconURL == icon)
    await harness.actions.rememberFavicons([:], of: [saved])
    #expect(try await harness.store.favorites().first?.faviconURL == icon)
    harness.tabs.stop()
}

/// A two-tab split's row in an outline inside a window.
@MainActor
private struct SplitRowFixture {
    let outline: SidebarOutline
    let window: NSWindow
    let entry: SidebarEntry
    let cell: ItemCellView
    let split: SidebarItemID
    var panes: [SidebarItemID] = []

    init(_ harness: Harness) async throws {
        split = try await harness.store.insertItem(
            SidebarItem(spaceID: harness.space, kind: .split, section: .today, sortKey: "", createdAt: .now),
            placement: .top).id
        for name in ["left", "right"] {
            let tab = try await harness.store.createTab(in: harness.space, url: "https://\(name).example", title: name)
            try await harness.store.moveItem(tab.id, to: harness.space, section: .today, parent: split, placement: .bottom)
            panes.append(tab.id)
        }
        outline = SidebarOutline(actions: harness.actions)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 400), styleMask: [.borderless],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        outline.outlineView.frame = NSRect(x: 0, y: 0, width: 260, height: 400)
        window.contentView?.addSubview(outline.outlineView)
        outline.apply(try await harness.contents())
        entry = try #require(outline.rows.entry(for: split))
        let row = outline.outlineView.row(forItem: entry)
        cell = try #require(outline.outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? ItemCellView)
        window.contentView?.layoutSubtreeIfNeeded()
    }
}

/// A click on a split's row focuses the tab whose tile is under it, and ending a
/// rename without a change brings the tiles back.
@MainActor
@Test func splitTilesTakeClicksAndSurviveRenaming() async throws {
    let harness = try await Harness()
    let fixture = try await SplitRowFixture(harness)
    let (outline, cell) = (fixture.outline, fixture.cell)
    let row = outline.outlineView.row(forItem: fixture.entry)

    let application = NSApplication.shared
    for (tile, pane) in zip(cell.tiles.tiles, fixture.panes) {
        let point = tile.convert(NSPoint(x: tile.bounds.midX, y: tile.bounds.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
                                                    windowNumber: fixture.window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 0))
        application.postEvent(click, atStart: true)
        _ = application.nextEvent(matching: .leftMouseUp, until: .now + 1, inMode: .default, dequeue: true)
        #expect(outline.clickedPane(inRow: row) == pane)
    }

    outline.beginRename(fixture.entry)
    #expect(cell.tiles.isHidden && !cell.title.isHidden)
    outline.refreshVisibleRows()
    #expect(!cell.title.isHidden, "a refresh does not end the rename")
    outline.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: cell.title))
    #expect(!cell.tiles.isHidden && cell.title.isHidden)
    try await Task.sleep(for: .milliseconds(50))
    #expect(try await harness.store.item(fixture.split)?.titleOverride == nil,
            "the joined titles are not saved as a name")
}

/// Escape while renaming a split saves nothing and brings the tiles back.
@MainActor
@Test func escapeCancelsRenamingASplit() async throws {
    let harness = try await Harness()
    let fixture = try await SplitRowFixture(harness)
    let (outline, cell) = (fixture.outline, fixture.cell)

    // Sent through the field editor, as a key press would be.
    outline.beginRename(fixture.entry)
    let editor = try #require(cell.title.currentEditor() as? NSTextView)
    editor.insertText("Draft", replacementRange: editor.selectedRange())
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(!cell.title.isEditable && cell.title.currentEditor() == nil)
    #expect(!cell.tiles.isHidden && cell.title.isHidden)
    #expect(cell.title.stringValue == "left | right")
    try await Task.sleep(for: .milliseconds(50))
    #expect(try await harness.store.item(fixture.split)?.titleOverride == nil)

    // An edit that ended without any callback: the next refresh repairs the row.
    outline.beginRename(fixture.entry)
    cell.title.abortEditing()
    outline.refreshVisibleRows()
    #expect(!cell.title.isEditable && !cell.tiles.isHidden && cell.title.isHidden)
}
