import AppKit
import AppShell
import BrowserCore
import EngineKit
@testable import Sidebar
import Testing

/// Outer (Inner (c, d), a, b, split (l, r)) in Pinned, and one Today tab.
@MainActor
private struct FolderLayout {
    let space = SpaceID()
    var outer: SidebarItem
    var inner: SidebarItem
    let split: SidebarItem
    let tabs: [String: SidebarItem]

    init() {
        let space = space
        func item(_ kind: SidebarItem.Kind, _ title: String, in parent: SidebarItemID?, _ key: String,
                  section: SidebarItem.Section = .pinned) -> SidebarItem {
            SidebarItem(spaceID: space, parentID: parent, kind: kind, section: section, title: title, sortKey: key,
                        createdAt: .now)
        }
        outer = item(.folder, "Outer", in: nil, "a")
        inner = item(.folder, "Inner", in: outer.id, "a")
        split = item(.split, "Split", in: outer.id, "d")
        tabs = [
            "a": item(.tab, "a", in: outer.id, "b"),
            "b": item(.tab, "b", in: outer.id, "c"),
            "c": item(.tab, "c", in: inner.id, "a"),
            "d": item(.tab, "d", in: inner.id, "b"),
            "l": item(.tab, "l", in: split.id, "a"),
            "r": item(.tab, "r", in: split.id, "b"),
            "today": item(.tab, "today", in: nil, "a", section: .today),
        ]
    }

    var contents: SpaceContents { SpaceContents(items: [outer, inner, split] + Array(tabs.values)) }

    func id(_ title: String) -> SidebarItemID { tabs[title]!.id }

    static func payload(collapsed: Bool) throws -> JSONText { try JSONText(FolderPayload(collapsed: collapsed)) }
}

@MainActor
private func titles(_ entries: [SidebarEntry]?) -> [String] { (entries ?? []).compactMap { $0.item?.title } }

@MainActor
@Test func aCollapsedFolderKeepsItsOpenTabs() throws {
    var layout = FolderLayout()
    layout.outer.payload = try FolderLayout.payload(collapsed: true)
    let rows = SidebarRows()
    rows.update(layout.contents)
    let outer = try #require(rows.entry(for: layout.outer.id))
    #expect(outer.isCollapsed && !outer.showsOpenTabsOnly, "nothing open: collapses natively")

    #expect(rows.update(layout.contents, openItems: [layout.id("a")]), "a hidden tab opened: reload")
    #expect(titles(outer.shownChildren) == ["a"])
    #expect(titles(outer.children) == ["Inner", "a", "b", "Split"])
    #expect(!rows.update(layout.contents, openItems: [layout.id("a")]), "same open tabs: no reload")
    #expect(!rows.update(layout.contents, openItems: [layout.id("a"), layout.id("today")]), "unrelated tab: no reload")

    rows.update(layout.contents, openItems: [layout.id("a"), layout.id("r")])
    #expect(titles(outer.shownChildren) == ["a", "Split"], "a split is open when a pane is")

    #expect(rows.update(layout.contents), "the last open tab closed: reload")
    #expect(!outer.showsOpenTabsOnly)
}

@MainActor
@Test func expandingANestedFolderExpandsTheFoldersAroundIt() throws {
    let layout = FolderLayout()
    let rows = SidebarRows()
    rows.update(layout.contents, openItems: [layout.id("c")])
    let outer = try #require(rows.entry(for: layout.outer.id))
    let inner = try #require(rows.entry(for: layout.inner.id))

    #expect(rows.setCollapsed(outer, true) == [outer])
    #expect(titles(outer.shownChildren) == ["Inner"])
    #expect(titles(inner.shownChildren) == ["c"])

    #expect(rows.setCollapsed(inner, false) == [outer])
    #expect(titles(outer.shownChildren) == ["Inner", "a", "b", "Split"])
    #expect(titles(inner.shownChildren) == ["c", "d"])
}

@MainActor
@Test func updatesBeforeTheStoreWriteKeepTheClickedState() throws {
    var layout = FolderLayout()
    let rows = SidebarRows()
    let open: Set<SidebarItemID> = [layout.id("a")]
    rows.update(layout.contents, openItems: open)
    let outer = try #require(rows.entry(for: layout.outer.id))
    _ = rows.setCollapsed(outer, true)

    #expect(!rows.update(layout.contents, openItems: open))
    #expect(outer.isCollapsed, "a page event must not undo the click")
    layout.outer.payload = try FolderLayout.payload(collapsed: true)
    #expect(!rows.update(layout.contents, openItems: open), "the write changes nothing on screen")
    layout.outer.payload = try FolderLayout.payload(collapsed: false)
    #expect(rows.update(layout.contents, openItems: open), "changed elsewhere")
    #expect(!outer.isCollapsed)
}

@MainActor
@Test func dropsInACollapsedFolderCountShownRows() throws {
    let layout = FolderLayout()
    let rows = SidebarRows()
    rows.update(layout.contents, openItems: [layout.id("b")])
    let outer = try #require(rows.entry(for: layout.outer.id))
    let dragged = try #require(rows.entry(for: layout.id("today")))
    _ = rows.setCollapsed(outer, true)

    func placement(_ index: Int) -> Placement<SidebarItemID>? {
        DropResolver.destination(rows: rows, parent: outer, index: index, dragged: dragged)?.placement
    }
    #expect(placement(0) == .before(layout.id("b")))
    #expect(placement(1) == .after(layout.id("b")))
    #expect(placement(-1) == .after(layout.split.id), "onto the folder: after everything in it")
}

// MARK: The outline itself

/// A real sidebar over an in-memory store: Folder (A, B, C) in Pinned, with only A open.
@MainActor
struct FolderList {
    let shell: Shell
    let container: SidebarContainerView
    let folder: SidebarItemID
    var outline: SidebarOutline { container.outline }
    var tabs: TabManager { shell.tabManager }

    init(childTitles: [String] = ["A", "B", "C"], activateFirst: Bool = true) async throws {
        let store = try BrowserStore.inMemory()
        shell = Shell(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-sidebar-folder"))
        await shell.tabManager.start()
        let space = try #require(shell.tabManager.activeSpaceID)
        container = SidebarContainerView(shell: shell)
        folder = try #require(await container.outline.actions.newFolder(in: space))
        for title in childTitles {
            _ = try await store.createTab(in: space, url: "https://\(title).test/", title: title, section: .pinned,
                                          parent: folder, placement: .bottom)
        }
        try await settle { $0.outline.rows.entry(for: $0.folder)?.children.count == childTitles.count }
        guard activateFirst, let first = childTitles.first else { return }
        await tabs.activate(try id(first))
        try await settle { $0.entry.containsOpenItem }
    }

    var entry: SidebarEntry { outline.rows.entry(for: folder)! }

    func id(_ title: String) throws -> SidebarItemID {
        try #require(entry.children.first { $0.item?.title == title }?.itemID)
    }

    /// The titles of the rows inside the folder, as the outline has them.
    var shownTitles: [String] {
        let view = outline.outlineView
        return (0..<view.numberOfRows).compactMap { row in
            guard let entry = view.item(atRow: row) as? SidebarEntry, view.level(forRow: row) == 1 else { return nil }
            return entry.item?.title
        }
    }

    func settle(_ condition: (FolderList) -> Bool) async throws {
        for _ in 0..<200 where !condition(self) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition(self))
    }

    func stop() {
        container.favorites.stop()
        tabs.stop()
    }
}

/// Just enough of a drag to drop a sidebar item or a link on the outline.
@MainActor
final class ItemDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let draggingDestinationWindow: NSWindow? = nil
    let draggingSourceOperationMask: NSDragOperation = .move
    let draggingLocation: NSPoint = .zero
    let draggedImageLocation: NSPoint = .zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(_ id: SidebarItemID) {
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.setString(id.rawValue, forType: .sidebarItem)
    }

    init(link: URL) {
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects([link as NSURL])
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@MainActor
@Test func clickingAFolderHidesAndShowsItsClosedTabs() async throws {
    let list = try await FolderList()
    defer { list.stop() }
    #expect(list.shownTitles == ["A", "B", "C"])

    list.outline.toggleFolder(list.entry)
    #expect(list.shownTitles == ["A"])
    try await list.settle { $0.entry.item.map { FolderPayload.decode($0).collapsed } == true }
    #expect(list.shownTitles == ["A"], "still collapsed after the store write")

    // Another tab activated while collapsed joins the first one.
    await list.tabs.activate(try list.id("C"))
    try await list.settle { $0.shownTitles == ["A", "C"] }

    list.outline.toggleFolder(list.entry)
    #expect(list.shownTitles == ["A", "B", "C"])
    try await list.settle { $0.entry.item.map { FolderPayload.decode($0).collapsed } == false }
    #expect(list.shownTitles == ["A", "B", "C"])
}

@MainActor
@Test func closingTheLastOpenTabLeavesOnlyTheFolderRow() async throws {
    let list = try await FolderList()
    defer { list.stop() }
    list.outline.toggleFolder(list.entry)
    _ = await list.tabs.openTab(URL(string: "https://today.test/")!)
    #expect(list.shownTitles == ["A"], "open but not active")
    await list.tabs.close(try list.id("A"))
    try await list.settle { $0.shownTitles.isEmpty }
    #expect(!list.outline.outlineView.isItemExpanded(list.entry))

    // With nothing open, the folder expands and collapses natively.
    list.outline.toggleFolder(list.entry)
    try await list.settle { $0.shownTitles == ["A", "B", "C"] && !$0.entry.isCollapsed }
    list.outline.toggleFolder(list.entry)
    try await list.settle { $0.shownTitles.isEmpty && $0.entry.isCollapsed }
}

@MainActor
@Test func nativeCollapsesKeepOpenTabsToo() async throws {
    let list = try await FolderList()
    defer { list.stop() }
    // What the arrow keys and accessibility actions do.
    list.outline.outlineView.collapseItem(list.entry)
    try await list.settle { $0.shownTitles == ["A"] }
    #expect(list.entry.isCollapsed)
}

@MainActor
@Test func quickTogglesSaveTheLastState() async throws {
    let list = try await FolderList()
    defer { list.stop() }
    for _ in 0..<10 {
        list.outline.setFolderCollapsed(list.entry, true)
        list.outline.setFolderCollapsed(list.entry, false)
    }
    await list.outline.folderSave?.value
    let stored = try #require(try await list.shell.store.item(list.folder))
    #expect(!FolderPayload.decode(stored).collapsed)
    try await list.settle { $0.shownTitles == ["A", "B", "C"] && !$0.entry.isCollapsed }
}

private enum DropFolderState: CaseIterable, Sendable {
    case expanded, collapsed, empty
}

@MainActor
@Test(arguments: DropFolderState.allCases)
private func folderDropKeepsColumnFullWidthAfterResize(state: DropFolderState) async throws {
    let titles = state == .empty ? [] : ["Reader1", "Reader2"]
    // An open child keeps a collapsed folder partially expanded, bypassing native expansion.
    let list = try await FolderList(childTitles: titles, activateFirst: false)
    defer { list.stop() }
    let outline = list.outline
    let view = outline.outlineView
    let space = try #require(list.tabs.activeSpaceID)
    await outline.actions.rename(list.folder, to: "Reading")
    let papa = try await list.tabs.store.createTab(in: space, url: "https://papa.test/", title: "Papa",
                                                   section: .pinned, placement: .bottom)
    try await list.settle { $0.entry.item?.displayTitle == "Reading" && $0.outline.rows.entry(for: papa.id) != nil }
    let frame = NSRect(x: 0, y: 0, width: 240, height: 600)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = list.container
    func checkWidth(_ expected: CGFloat) {
        list.container.layoutSubtreeIfNeeded()
        #expect(view.bounds.width == expected)
        #expect(view.outlineTableColumn?.width == view.bounds.width)
    }
    if state == .collapsed {
        outline.toggleFolder(list.entry)
        try await list.settle { $0.entry.isCollapsed && !view.isItemExpanded($0.entry) }
    } else if state == .expanded {
        #expect(view.isItemExpanded(list.entry))
    }
    checkWidth(220)
    outline.isDragSourceActive = true
    let accepted = outline.outlineView(view, acceptDrop: ItemDrag(papa.id), item: list.entry, childIndex: -1)
    try #require(accepted)
    checkWidth(220)
    try await list.settle { list in
        list.outline.pendingContents?.pinned.first { $0.id == list.folder }?.children.last?.id == papa.id
    }
    outline.isDragSourceActive = false
    outline.dragDidEnd()
    try await list.settle {
        $0.outline.pendingDropExpansions.isEmpty && $0.outline.pendingContents == nil && !$0.entry.isCollapsed
            && $0.shownTitles == titles + ["Papa"]
    }
    checkWidth(220)
    window.setContentSize(NSSize(width: 210, height: 600))
    checkWidth(190)
    window.setContentSize(NSSize(width: 320, height: 600))
    checkWidth(300)
}

@MainActor
@Test func droppingOntoACollapsedFolderExpandsIt() async throws {
    let list = try await FolderList()
    defer { list.stop() }
    let dropped = try #require(await list.tabs.openTab(URL(string: "https://today.test/")!))
    try await list.settle { $0.outline.rows.entry(for: dropped) != nil }
    list.outline.toggleFolder(list.entry)
    #expect(list.shownTitles == ["A"])

    #expect(list.outline.outlineView(list.outline.outlineView, acceptDrop: ItemDrag(dropped), item: list.entry, childIndex: -1))
    try await list.settle { $0.shownTitles.count == 4 }
    #expect(list.entry.children.last?.itemID == dropped)
    #expect(!list.entry.isCollapsed)
}

@MainActor
@Test func draggingAnOpenTabOutOfACollapsedFolder() async throws {
    let list = try await FolderList()
    defer { list.stop() }
    let dragged = try list.id("A")
    list.outline.toggleFolder(list.entry)
    // Top level, just below the folder.
    #expect(list.outline.outlineView(list.outline.outlineView, acceptDrop: ItemDrag(dragged), item: nil, childIndex: 1))
    try await list.settle { $0.outline.rows.pinnedRoots.map(\.itemID) == [$0.folder, dragged] }
    #expect(list.shownTitles.isEmpty)
    #expect(list.entry.isCollapsed)
}

@MainActor
@Test(arguments: [false, true])
func sidebarDragCompletionClearsTargetOnce(exitedFirst: Bool) {
    let view = SidebarOutlineView()
    let drag = ItemDrag(link: URL(fileURLWithPath: "/tmp"))
    var completions = 0
    view.onDropTargetEnded = { completions += 1 }

    _ = view.draggingEntered(drag)
    #expect(view.isDropTargeted)
    if exitedFirst { view.draggingExited(drag) }
    view.draggingEnded(drag)

    #expect(!view.isDropTargeted)
    #expect(completions == 1)
}
