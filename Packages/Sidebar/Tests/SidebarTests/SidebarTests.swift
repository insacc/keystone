import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit
@testable import Sidebar
import Testing

/// Rows use DesignSystem's hover wash; the active row shows its card instead.
@MainActor
@Test func sidebarRowsShareTheHoverWash() {
    let row = SidebarRowView()
    #expect(row.washOpacity == 0)
    row.setHovered(true)
    #expect(row.washOpacity == Interaction.hoverOpacity)
    row.isActive = true
    #expect(row.washOpacity == 0)
    let cell = ItemCellView()
    #expect(cell.close.toolTip == "Close tab")
    #expect(cell.close.intrinsicContentSize == NSSize(width: 20, height: 20))
}

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(SidebarFeature())
    #expect(registry.installedFeatureIDs == [SidebarFeature.id])
    #expect(registry.sidebarContent.makeContent != nil)
    #expect(registry.commands.command("sidebar.newFolder")?.shortcut
            == KeyboardShortcut("n", modifiers: [.command, .option, .shift]))
    #expect(registry.commands.command("sidebar.clearToday") != nil)
}

@Test func urlBarShowsTheDomainOnly() {
    #expect(URLField.displayText(for: URL(string: "https://www.example.com/a/b?c=d")) == "example.com")
    #expect(URLField.displayText(for: URL(string: "http://news.ycombinator.com/item")) == "news.ycombinator.com")
    #expect(URLField.displayText(for: URL(string: "about:blank")) == "about:blank")
    #expect(URLField.displayText(for: nil) == "")
}

/// The window must not focus the URL field on its own: it would stay in editing
/// mode and show the full URL (or nothing) instead of the domain.
@MainActor
@Test func urlFieldTakesFocusOnlyWhenAsked() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled],
                          backing: .buffered, defer: false)
    let field = URLField()
    window.contentView?.addSubview(field)
    #expect(!field.acceptsFirstResponder)
    window.makeFirstResponder(field)
    #expect(!field.isEditing)
    #expect(window.firstResponder !== field && window.firstResponder !== field.currentEditor())
    field.currentURL = URL(string: "https://news.ycombinator.com/item?id=1")
    #expect(field.stringValue == "news.ycombinator.com")
    field.beginEditing(newTab: false)
    #expect(field.isEditing)
    #expect(field.stringValue == "https://news.ycombinator.com/item?id=1")
}

/// A click the command bar handles must not also put the field into edit mode.
@MainActor
@Test func clickingTheURLFieldOpensTheLocationCommand() throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled],
                          backing: .buffered, defer: false)
    let field = URLField()
    window.contentView?.addSubview(field)
    field.currentURL = URL(string: "https://news.ycombinator.com/item?id=1")
    var opened = 0
    field.onOpenLocation = {
        opened += 1
        return true
    }
    let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                clickCount: 1, pressure: 1))
    field.mouseDown(with: click)
    #expect(opened == 1)
    #expect(!field.isEditing)
    #expect(!field.acceptsFirstResponder)
    #expect(field.stringValue == "news.ycombinator.com")
}

/// Without the hidden disclosure triangle's gutter, top-level cells start at the row's
/// edge and children one indentation step in.
@MainActor
@Test func outlineCellsStartAtTheRowEdge() {
    let outline = SidebarOutlineView(frame: NSRect(x: 0, y: 0, width: 240, height: 400))
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.indentationPerLevel = 14
    let source = TwoLevelSource()
    outline.dataSource = source
    outline.reloadData()
    outline.expandItem("parent")
    #expect(outline.numberOfRows == 2)
    #expect(outline.frameOfCell(atColumn: 0, row: 0).minX == 0)
    #expect(outline.frameOfCell(atColumn: 0, row: 1).minX == 14)
}

@MainActor
private final class TwoLevelSource: NSObject, NSOutlineViewDataSource {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil || (item as? String) == "parent" ? 1 : 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        item == nil ? "parent" : "child"
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? String) == "parent"
    }
}

@Test func unloadedPagesFallBackToTheSiteIcon() {
    #expect(FaviconCache.fallbackURL(forPage: "https://news.ycombinator.com/item?id=1")
            == "https://news.ycombinator.com/favicon.ico")
    #expect(FaviconCache.fallbackURL(forPage: "http://example.com") == "http://example.com/favicon.ico")
    #expect(FaviconCache.fallbackURL(forPage: "about:blank") == nil)
    #expect(FaviconCache.fallbackURL(forPage: nil) == nil)
}

@Test func favoritesMatchTabsBySite() {
    let favorite = Favorite(url: "https://www.github.com/", title: "GitHub", sortKey: "a")
    #expect(FavoriteMatching.matches(favorite, url: URL(string: "https://github.com/insacc")))
    #expect(!FavoriteMatching.matches(favorite, url: URL(string: "https://gitlab.com/")))
    let space = SpaceID()
    let items = [
        SidebarItem(spaceID: space, kind: .tab, section: .today, currentURL: "https://gitlab.com", title: "",
                    sortKey: "a", createdAt: .now),
        SidebarItem(spaceID: space, kind: .tab, section: .pinned, pinnedURL: "https://github.com/x",
                    currentURL: "https://github.com/x/y", title: "", sortKey: "b", createdAt: .now),
    ]
    #expect(FavoriteMatching.tab(for: favorite, in: items)?.id == items[1].id)
}

// MARK: Rows and drop resolution

@MainActor
private struct Layout {
    let space = SpaceID()
    let folder: SidebarItem
    let inFolder: SidebarItem
    let pinned: SidebarItem
    let todayA: SidebarItem
    let todayB: SidebarItem

    init() {
        let space = space
        func tab(_ section: SidebarItem.Section, parent: SidebarItemID? = nil, _ key: String) -> SidebarItem {
            SidebarItem(spaceID: space, parentID: parent, kind: .tab, section: section, currentURL: "https://\(key).test",
                        title: key, sortKey: key, createdAt: .now)
        }
        let folder = SidebarItem(spaceID: space, kind: .folder, section: .pinned, title: "Folder", sortKey: "a",
                                 createdAt: .now)
        self.folder = folder
        inFolder = tab(.pinned, parent: folder.id, "f")
        pinned = tab(.pinned, "p")
        todayA = tab(.today, "ta")
        todayB = tab(.today, "tb")
    }

    var contents: SpaceContents {
        SpaceContents(items: [folder, inFolder, pinned, todayA, todayB])
    }
}

@MainActor
@Test func rowsListPinnedDividerNewTabThenToday() {
    let layout = Layout()
    let rows = SidebarRows()
    #expect(rows.update(layout.contents))
    #expect(rows.pinnedCount == 2)
    let expected: [SidebarEntry.Key] = [
        .item(layout.folder.id), .item(layout.pinned.id), .divider, .newTab,
        .item(layout.todayA.id), .item(layout.todayB.id),
    ]
    #expect(rows.roots.map(\.key) == expected)
    #expect(rows.entry(for: layout.folder.id)?.children.map(\.itemID) == [layout.inFolder.id])

    let folderEntry = rows.entry(for: layout.folder.id)
    #expect(!rows.update(layout.contents), "same structure: no reload")
    #expect(rows.entry(for: layout.folder.id) === folderEntry, "entries keep their identity")
}

@MainActor
@Test func aSplitIsOneRowWithItsTabsAsPanes() {
    let space = SpaceID()
    let split = SidebarItem(spaceID: space, kind: .split, section: .today, sortKey: "a", createdAt: .now)
    let panes = ["l", "r"].map {
        SidebarItem(spaceID: space, parentID: split.id, kind: .tab, section: .today, currentURL: "https://\($0).test",
                    title: $0, sortKey: $0, createdAt: .now)
    }
    let rows = SidebarRows()
    rows.update(SpaceContents(items: [split] + panes))
    let entry = rows.entry(for: split.id)
    #expect(entry?.children.isEmpty == true, "not expandable")
    #expect(entry?.panes.map(\.id) == panes.map(\.id))
    #expect(rows.roots.map(\.key).contains(.item(split.id)))
    #expect(!rows.roots.map(\.key).contains(.item(panes[0].id)))
    // Removing a pane is a structural change.
    #expect(rows.update(SpaceContents(items: [split, panes[0]])))
    #expect(ItemCellView.sideBySide([NSImage(), NSImage(), NSImage()]).size.width == 52)

    let menus = SidebarItemMenuRegistry()
    menus.register("split") { item in item.kind == .tab ? [SidebarItemMenuItem(title: "Open in Split View") {}] : [] }
    #expect(menus.items(for: panes[0]).map(\.title) == ["Open in Split View"])
    #expect(menus.items(for: split).isEmpty)
}

/// A split's row shows a tile per tab; cells are reused, so a tab's row shows none.
@MainActor
@Test func splitRowsShowOneTilePerTab() {
    let space = SpaceID()
    var split = SidebarItem(spaceID: space, kind: .split, section: .today, sortKey: "a", createdAt: .now)
    let tab = SidebarItem(spaceID: space, kind: .tab, section: .today, currentURL: "https://t.test", title: "Tab",
                          sortKey: "b", createdAt: .now)
    let ids = [SidebarItemID("l"), SidebarItemID("r")]
    let panes = ids.map { SplitRowTiles.Pane(id: $0, title: $0.rawValue, image: nil, isActive: $0 == ids[1]) }
    let cell = ItemCellView(frame: NSRect(x: 0, y: 0, width: 240, height: 32))
    cell.configureSplit(item: split, panes: panes)
    cell.layoutSubtreeIfNeeded()
    #expect(!cell.tiles.isHidden && cell.title.isHidden && cell.icon.isHidden)
    #expect(cell.tiles.tiles.map(\.isActive) == [false, true])
    #expect(cell.title.stringValue == "l | r", "renaming starts from it")
    let bounds = cell.tiles.bounds
    #expect(cell.tiles.pane(at: NSPoint(x: bounds.minX + 5, y: bounds.midY)) == ids[0])
    #expect(cell.tiles.pane(at: NSPoint(x: bounds.maxX - 5, y: bounds.midY)) == ids[1])
    #expect(cell.tiles.pane(at: NSPoint(x: bounds.maxX + 50, y: bounds.midY)) == nil)
    #expect(abs(cell.tiles.tiles[0].frame.width - cell.tiles.tiles[1].frame.width) <= 1)

    split.titleOverride = "Work"
    cell.configureSplit(item: split, panes: panes)
    #expect(cell.tiles.isHidden && !cell.title.isHidden && !cell.icon.isHidden)
    #expect(cell.title.stringValue == "Work")

    split.titleOverride = nil
    cell.configureSplit(item: split, panes: panes)
    cell.configure(item: tab, state: nil, image: nil)
    #expect(cell.tiles.isHidden && !cell.title.isHidden && !cell.icon.isHidden)
}

@MainActor
@Test func dropsResolveToSectionsFoldersAndPositions() throws {
    let layout = Layout()
    let rows = SidebarRows()
    rows.update(layout.contents)
    let dragged = try #require(rows.entry(for: layout.todayB.id))
    let folder = try #require(rows.entry(for: layout.folder.id))

    // Top of Pinned.
    #expect(DropResolver.destination(rows: rows, parent: nil, index: 0, dragged: dragged)
        == DropDestination(section: .pinned, parent: nil, placement: .before(layout.folder.id)))
    // End of Pinned (just above the divider).
    #expect(DropResolver.destination(rows: rows, parent: nil, index: 2, dragged: dragged)
        == DropDestination(section: .pinned, parent: nil, placement: .after(layout.pinned.id)))
    // Below "+ New Tab": top of Today.
    #expect(DropResolver.destination(rows: rows, parent: nil, index: 4, dragged: dragged)
        == DropDestination(section: .today, parent: nil, placement: .before(layout.todayA.id)))
    // End of Today, skipping the dragged tab itself.
    #expect(DropResolver.destination(rows: rows, parent: nil, index: 6, dragged: dragged)
        == DropDestination(section: .today, parent: nil, placement: .after(layout.todayA.id)))
    // Onto the folder: inside, at the end.
    #expect(DropResolver.destination(rows: rows, parent: folder, index: -1, dragged: dragged)
        == DropDestination(section: .pinned, parent: layout.folder.id, placement: .after(layout.inFolder.id)))
    // Onto a tab: not a destination.
    #expect(DropResolver.destination(rows: rows, parent: rows.entry(for: layout.pinned.id), index: -1,
                                     dragged: dragged) == nil)
    // A folder cannot go into itself or into Today.
    #expect(DropResolver.destination(rows: rows, parent: folder, index: 0, dragged: folder) == nil)
    #expect(DropResolver.destination(rows: rows, parent: nil, index: 5, dragged: folder) == nil)
    // A dropped link (no dragged item).
    #expect(DropResolver.destination(rows: rows, parent: nil, index: 3, dragged: nil)?.section == .today)
}

@MainActor
@Test func localMovesUpdateTheModelForAnimation() throws {
    let layout = Layout()
    let rows = SidebarRows()
    rows.update(layout.contents)
    let todayB = try #require(rows.entry(for: layout.todayB.id))
    let folder = try #require(rows.entry(for: layout.folder.id))

    let pin = try #require(rows.move(todayB, toParent: nil, index: 1))
    #expect(pin.fromIndex == 5 && pin.toIndex == 1)
    #expect(rows.pinnedCount == 3)
    #expect(todayB.item?.section == .pinned)

    let intoFolder = try #require(rows.move(todayB, toParent: folder, index: 0))
    #expect(intoFolder.fromParent == nil && intoFolder.toIndex == 0)
    #expect(folder.children.map(\.itemID) == [layout.todayB.id, layout.inFolder.id])
    #expect(rows.pinnedCount == 2)
    #expect(todayB.item?.parentID == layout.folder.id)

    #expect(rows.move(todayB, toParent: folder, index: 1) == nil, "dropping in place does nothing")
}

@MainActor
@Test func placementSkipsTheDraggedItem() {
    let ids = [SidebarItemID("a"), SidebarItemID("b"), SidebarItemID("c")]
    #expect(DropResolver.placement(in: ids, at: 1, excluding: ids[1]) == .before(ids[2]))
    #expect(DropResolver.placement(in: ids, at: 3, excluding: ids[2]) == .after(ids[1]))
    #expect(DropResolver.placement(in: [], at: 0, excluding: nil) == .bottom)
}
