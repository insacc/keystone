import AppKit
import AppShell
import BrowserCore
import EngineKit
@testable import Sidebar
import Testing

/// A window whose pointer position the test sets.
private final class PointerWindow: NSWindow {
    var pointer = NSPoint(x: -100, y: -100)
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
}

/// A scrollable tab list, wired the way `SidebarContainerView` wires it.
@MainActor
private struct HoverList {
    let outline: SidebarOutline
    let scroll = SidebarScrollView(trailingGutter: 10)
    let window = PointerWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 300), styleMask: [.borderless],
                               backing: .buffered, defer: false)
    var view: SidebarOutlineView { outline.outlineView }

    init() throws {
        let shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                          engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-sidebar-hover"))
        outline = SidebarOutline(actions: SidebarActions(tabs: shell.tabManager))
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: 240, height: 300)
        scroll.documentView = outline.outlineView
        outline.followScrolling(of: scroll)
        window.contentView?.addSubview(scroll)
        let space = SpaceID()
        outline.apply(SpaceContents(items: (0..<100).map { index in
            SidebarItem(spaceID: space, kind: .tab, section: .today, title: "Tab \(index)",
                        sortKey: String(format: "%03d", index), createdAt: .now)
        }))
        window.layoutIfNeeded()
    }

    func scroll(to offset: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
        window.layoutIfNeeded()
    }

    /// Rows showing the hover wash.
    var hoveredRows: [Int] {
        (0..<view.numberOfRows).filter { row in
            (view.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView)?.isHovered == true
        }
    }

    /// Rows showing ✕.
    var closableRows: [Int] {
        (0..<view.numberOfRows).filter { row in
            let cell = view.view(atColumn: 0, row: row, makeIfNecessary: false) as? ItemCellView
            return (cell?.close.alphaValue ?? 0) > 0
        }
    }

    var rowUnderPointer: Int { view.row(at: view.convert(window.pointer, from: nil)) }
}

@MainActor
@Test func onlyTheRowUnderThePointerIsHoveredWhileScrolling() throws {
    let list = try HoverList()
    list.window.pointer = NSPoint(x: 100, y: 150)
    list.view.reportPointer()
    // Small steps, jumps past the visible rows, and back.
    for offset in [0, 10, 40, 75, 400, 1500, 2400, 900, 35, 0] as [CGFloat] {
        list.scroll(to: offset)
        #expect(list.rowUnderPointer >= 0)
        #expect(list.hoveredRows == [list.rowUnderPointer], "offset \(offset)")
        #expect(list.closableRows == [list.rowUnderPointer], "offset \(offset)")
    }
}

@MainActor
@Test func hoverClearsWhenThePointerLeavesTheList() throws {
    let list = try HoverList()
    list.window.pointer = NSPoint(x: 100, y: 150)
    list.view.reportPointer()
    #expect(list.hoveredRows == [list.rowUnderPointer])
    // The scroller gutter is not part of any row.
    list.window.pointer = NSPoint(x: 235, y: 150)
    list.view.reportPointer()
    #expect(list.hoveredRows.isEmpty)
    // Momentum scrolling goes on after the pointer has left.
    list.window.pointer = NSPoint(x: 100, y: 150)
    list.view.reportPointer()
    list.window.pointer = NSPoint(x: 600, y: 150)
    list.scroll(to: 500)
    #expect(list.hoveredRows.isEmpty)
    #expect(list.closableRows.isEmpty)
}

/// The highlight leaves the whole gap free between two neighbouring rows.
@MainActor
@Test func rowsKeepAGapBetweenTheirHighlights() throws {
    let list = try HoverList()
    let rows = (0..<list.view.numberOfRows).filter { list.view.rect(ofRow: $0).maxY < 300 }
    let tabRows = rows.filter { list.view.view(atColumn: 0, row: $0, makeIfNecessary: true) is ItemCellView }
    let first = try #require(tabRows.first)
    let pitch = list.view.rect(ofRow: first + 1).minY - list.view.rect(ofRow: first).minY
    #expect(pitch == SidebarOutline.rowHeight + SidebarOutline.rowSpacing)
    let rowView = try #require(list.view.rowView(atRow: first, makeIfNecessary: true) as? SidebarRowView)
    rowView.layoutSubtreeIfNeeded()
    #expect(rowView.highlightRect.height == SidebarOutline.rowHeight)
    #expect(rowView.highlightRect.midY == rowView.bounds.midY)
}

@MainActor
@Test func recycledCellsStartUnhovered() {
    let cell = ItemCellView()
    let space = SpaceID()
    let item = SidebarItem(spaceID: space, kind: .tab, section: .pinned, pinnedURL: "https://a.test/",
                           currentURL: "https://a.test/b", title: "A", sortKey: "a", createdAt: .now)
    cell.configure(item: item, state: nil, image: nil)
    cell.setHovered(true)
    #expect(!cell.backToPinned.isHidden)
    cell.prepareForReuse()
    cell.configure(item: item, state: nil, image: nil)
    #expect(cell.close.alphaValue == 0)
    #expect(cell.backToPinned.isHidden)

    let divider = DividerCellView()
    divider.setHovered(true)
    divider.prepareForReuse()
    #expect(divider.clear.alphaValue == 0)
}
