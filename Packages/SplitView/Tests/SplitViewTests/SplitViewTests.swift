import AppKit
@testable import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import SplitView
import Testing

@MainActor
private struct Harness {
    let store: BrowserStore
    let tabs: TabManager
    let registry = FeatureRegistry()
    let components: SplitViewComponents
    var controller: SplitController { components.controller }

    init(store: BrowserStore? = nil, overlays: OverlayHost? = nil) async throws {
        self.store = try store ?? BrowserStore.inMemory()
        tabs = TabManager(store: self.store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-split"))
        components = SplitViewComponents(tabs: tabs, overlays: overlays)
        components.install(in: registry)
        await tabs.start()
    }

    func open(_ host: String) async throws -> SidebarItemID {
        let id = try #require(await tabs.openTab(URL(string: "https://\(host)/")!))
        await waitFor { tabs.contents.flattened.contains { $0.id == id } }
        return id
    }

    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func splits() -> [SidebarItem] { tabs.contents.flattened.filter { $0.kind == .split } }
}

@Test func layoutRatiosAndLengths() {
    let third: Double = 1.0 / 3.0
    #expect(SplitLayout().ratios(for: 3) == [third, third, third])
    #expect(SplitLayout(ratios: [1, 3]).ratios(for: 2) == [0.25, 0.75])
    #expect(SplitLayout(ratios: [0.5, 0.5]).ratios(for: 3).count == 3, "stale ratios reset")
    #expect(SplitLayout.lengths([0.1, 0.9], total: 1000) == [280, 720], "minimum pane width")
    #expect(SplitLayout.ratios(from: [300, 900]) == [0.25, 0.75])
    let layout = SplitLayout(orientation: .vertical, ratios: [0.4, 0.6])
    #expect(SplitLayout.decode(layout.payload) == layout)
    #expect(SplitLayout.decode(nil) == SplitLayout())
    #expect(SplitLayout.orientation(for: .bottom) == .vertical)

    let size = CGSize(width: 1000, height: 800)
    #expect(DropZones.edge(at: CGPoint(x: 50, y: 300), in: size) == .left)
    #expect(DropZones.edge(at: CGPoint(x: 950, y: 300), in: size) == .right)
    #expect(DropZones.edge(at: CGPoint(x: 500, y: 750), in: size) == .bottom)
    #expect(DropZones.edge(at: CGPoint(x: 500, y: 300), in: size) == .right, "the middle of the page takes drops")
}

@Test func dropZonesFollowTheSplitsDirection() {
    let size = CGSize(width: 1000, height: 800)
    #expect(DropZones.edge(at: CGPoint(x: 500, y: 50), in: size) == .top)
    #expect(DropZones.edge(at: CGPoint(x: 100, y: 50), in: size, axis: .horizontal) == .left)
    #expect(DropZones.edge(at: CGPoint(x: 100, y: 500), in: size, axis: .vertical) == .bottom)
    #expect(DropZones.edge(at: CGPoint(x: 1200, y: 50), in: size) == nil)
    #expect(DropZones.rect(for: .right, in: size, share: 0.25) == CGRect(x: 750, y: 0, width: 250, height: 800))
    #expect(DropZones.rect(for: .top, in: size) == CGRect(x: 0, y: 0, width: 1000, height: 400))
    #expect(SplitLayout.orientation(for: .top) == .vertical)
}

@Test func tightLayoutsShareTheSpaceEqually() {
    #expect(SplitLayout.minimumLength(total: 1000, count: 4) == 250)
    #expect(SplitLayout.minimumLength(total: 2000, count: 4) == 280)
    for length in SplitLayout.lengths([0.1, 0.2, 0.3, 0.4], total: 1000) { #expect(abs(length - 250) < 0.01) }
    let lengths = SplitLayout.lengths([0.05, 0.05, 0.45, 0.45], total: 1400)
    #expect(lengths.allSatisfy { $0 >= 279.99 }, "nobody gives up more than they can spare")
    #expect(abs(lengths.reduce(0, +) - 1400) < 0.01)
}

/// Relaunching with uneven panes keeps their sizes, on screen and in the store.
@MainActor
@Test func unevenSizesComeBackAfterARelaunch() async throws {
    let store = try BrowserStore.inMemory()
    var harness = try await Harness(store: store)
    let first = try await harness.open("first.example")
    let second = try await harness.open("second.example")
    let splitID = try #require(await harness.controller.drop(second, on: first, edge: .right))
    await harness.controller.setRatios([0.7, 0.3], for: splitID)
    harness.tabs.stop()

    harness = try await Harness(store: store)
    await harness.waitFor { harness.controller.panes(of: splitID).count == 2 }
    await harness.tabs.activate(second)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1208, height: 800), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let container = try #require(harness.registry.pageContent?(second) as? SplitContainerView)
    window.contentView?.addSubview(container)
    window.layoutIfNeeded()
    container.setFrameSize(NSSize(width: 1208, height: 800))
    window.layoutIfNeeded()
    // Longer than the 300 ms after which changed sizes are saved.
    try await Task.sleep(for: .milliseconds(450))
    #expect(container.panes.map(\.frame.width) == [840, 360])
    let saved = try #require(try await store.item(splitID))
    #expect(SplitLayout.decode(saved.payload).ratios == [0.7, 0.3])
    harness.tabs.stop()
}

/// The acceptance flow: three sites in a split, resize, restart, still there;
/// drag a fourth in; close panes back to a normal tab.
@MainActor
@Test func splitsGrowPersistAndShrinkBackToATab() async throws {
    let store = try BrowserStore.inMemory()
    var harness = try await Harness(store: store)
    let one = try await harness.open("one.example")
    let two = try await harness.open("two.example")
    let three = try await harness.open("three.example")

    // Drop "one" on the right of "three" (the active tab): a two-pane split.
    let splitID = try #require(await harness.controller.drop(one, on: three, edge: .right))
    #expect(harness.controller.panes(of: splitID).map(\.id) == [three, one])
    #expect(harness.tabs.activeItemID == one, "the dropped tab is focused")
    #expect(harness.tabs.visibleItemIDs == [three, one])
    // Then "two" on the left edge: it joins as the first pane.
    #expect(await harness.controller.drop(two, on: one, edge: .left) == splitID)
    #expect(harness.controller.panes(of: splitID).map(\.id) == [two, three, one])
    #expect(harness.splits().count == 1)

    // The page area shows the split's container with all three tabs.
    let container = try #require(harness.registry.pageContent?(one) as? SplitContainerView)
    #expect(container.paneIDs == [two, three, one])
    #expect(harness.tabs.activeItemID == two)
    #expect(container.panes.filter(\.isFocused).map(\.id) == [two], "only the focused pane is outlined")

    // Resize, then "restart" with the same store.
    await harness.controller.setRatios([0.2, 0.3, 0.5], for: splitID)
    harness.tabs.stop()
    harness = try await Harness(store: store)
    await harness.waitFor { harness.controller.panes(of: splitID).count == 3 }
    #expect(harness.controller.panes(of: splitID).map(\.id) == [two, three, one])
    let split = try #require(harness.splits().first)
    #expect(SplitLayout.decode(split.payload).ratios == [0.2, 0.3, 0.5])
    await harness.tabs.activate(splitID)
    #expect(harness.tabs.visibleItemIDs == [two, three, one])

    // A fourth tab joins; a fifth does not.
    let four = try await harness.open("four.example")
    let five = try await harness.open("five.example")
    await harness.tabs.activate(two)
    #expect(await harness.controller.drop(four, on: two, edge: .right) == splitID)
    #expect(harness.controller.panes(of: splitID).count == 4)
    #expect(await harness.controller.drop(five, on: two, edge: .right) == nil)

    // Close panes until one is left: it becomes a normal tab again.
    for pane in [four, one, three] { await harness.controller.closePane(pane) }
    await harness.waitFor { harness.splits().isEmpty }
    #expect(harness.splits().isEmpty)
    let remaining = try #require(try await store.item(two))
    #expect(remaining.parentID == nil)
    #expect(remaining.kind == .tab)
    #expect(try await store.archiveEntries().count == 3)
    harness.tabs.stop()
}

@MainActor
@Test func separateShortcutAndMenus() async throws {
    let harness = try await Harness()
    let first = try await harness.open("first.example")
    let second = try await harness.open("second.example")
    #expect(harness.registry.commands.command("split.withRecent")?.shortcut
            == KeyboardShortcut("d", modifiers: [.command, .shift]))
    #expect(harness.registry.shortcuts.conflicts.isEmpty)

    // ⇧⌘D splits the active tab with the most recent other one.
    await harness.controller.splitWithRecent()
    let split = try #require(harness.splits().first)
    #expect(Set(harness.controller.panes(of: split.id).map(\.id)) == [first, second])
    #expect(harness.components.menuItems(for: split).map(\.title) == ["Separate", "Toggle Layout"])

    await harness.controller.toggleOrientation(split.id)
    let toggled = try #require(try await harness.store.item(split.id))
    #expect(SplitLayout.decode(toggled.payload).orientation == .vertical)

    // "Separate" puts both tabs back where the split was.
    await harness.controller.separate(split.id)
    #expect(harness.splits().isEmpty)
    let today = harness.tabs.contents.flattened.filter { $0.kind == .tab }
    #expect(Set(today.map(\.id)) == [first, second])
    #expect(today.allSatisfy { $0.parentID == nil })

    // "Open in Split View" appears on other tabs.
    let other = try #require(harness.tabs.contents.flattened.first { $0.id != harness.tabs.activeItemID })
    #expect(harness.components.menuItems(for: other).map(\.title) == ["Open in Split View"])
    harness.tabs.stop()
}

@MainActor
@Test func pinnedSplitsStayPinned() async throws {
    let harness = try await Harness()
    let left = try await harness.open("left.example")
    let right = try await harness.open("right.example")
    let splitID = try #require(await harness.controller.drop(left, on: right, edge: .left))
    try await harness.store.pin(splitID)
    await harness.waitFor { harness.tabs.contents.flattened.first { $0.id == left }?.section == .pinned }
    let panes = harness.controller.panes(of: splitID)
    #expect(panes.map(\.id) == [left, right])
    #expect(panes.allSatisfy { $0.section == .pinned })

    // ⌘W closes the focused pane only: it stays in Pinned below the split, unloaded.
    await harness.tabs.activate(left)
    #expect(harness.registry.commands.perform("tab.close"))
    await harness.waitFor { harness.splits().isEmpty && harness.tabs.liveTab(for: left) == nil }
    await harness.waitFor { harness.tabs.visibleItemIDs == [right] }
    #expect(harness.splits().isEmpty, "one pane left is a normal tab")
    #expect(harness.tabs.contents.pinned.map(\.item.id) == [right, left])
    #expect(harness.tabs.liveTab(for: left) == nil, "the closed page does not load again")
    #expect(harness.tabs.activeItemID == right)
    #expect(harness.tabs.visibleItemIDs == [right])
    harness.tabs.stop()
}

/// Closing the last pane stays in the split although an unrelated tab is next in the sidebar.
@MainActor
@Test func closingAPaneKeepsFocusInTheSplit() async throws {
    let harness = try await Harness()
    let unrelated = try await harness.open("unrelated.example")
    let first = try await harness.open("first.example")
    let second = try await harness.open("second.example")
    let third = try await harness.open("third.example")
    let splitID = try #require(await harness.controller.drop(second, on: first, edge: .right))
    await harness.controller.drop(third, on: first, edge: .right)
    #expect(harness.controller.panes(of: splitID).map(\.id) == [first, second, third])
    #expect(harness.tabs.neighbour(of: third, in: harness.tabs.currentSession) == unrelated)

    await harness.controller.closePane(third)
    #expect(harness.tabs.activeItemID == second)
    #expect(harness.tabs.visibleItemIDs == [first, second])

    // ⌘W in a two-pane split leaves one normal tab, on screen.
    harness.registry.commands.perform("tab.close")
    await harness.waitFor { harness.splits().isEmpty }
    await harness.waitFor { harness.tabs.visibleItemIDs == [first] }
    #expect(harness.splits().isEmpty)
    #expect(harness.tabs.activeItemID == first)
    #expect(harness.tabs.visibleItemIDs == [first])

    // Outside a split ⌘W closes the tab as always.
    harness.registry.commands.perform("tab.close")
    await harness.waitFor { harness.tabs.activeItemID == unrelated }
    #expect(harness.tabs.activeItemID == unrelated)
    harness.tabs.stop()
}

@MainActor
@Test func theActiveTabSplitsWithTheMostRecentOne() async throws {
    let harness = try await Harness()
    let recent = try await harness.open("recent.example")
    let active = try await harness.open("active.example")
    await harness.controller.dropActive(active, edge: .top)
    let split = try #require(harness.splits().first)
    #expect(harness.controller.panes(of: split.id).map(\.id) == [active, recent])
    #expect(harness.controller.layout(of: split).orientation == .vertical)
    #expect(harness.tabs.activeItemID == active, "the dragged tab keeps focus")
    harness.tabs.stop()
}

/// A drag of `item` at a point of the drop zones (window coordinates).
@MainActor
private final class FakeDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingLocation: NSPoint
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { [.move, .copy] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(_ item: SidebarItemID, at location: NSPoint) {
        draggingLocation = location
        super.init()
        draggingPasteboard.setString(item.rawValue, forType: SidebarDrag.pasteboardType)
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

/// macOS passes drags through clear window areas, so every pixel needs some fill.
@MainActor
@Test func dropZonesAreNeverFullyTransparent() throws {
    let zones = DropZoneView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    for accepts in [true, false] {
        zones.acceptsDrops = accepts
        let bitmap = try #require(zones.bitmapImageRepForCachingDisplay(in: zones.bounds))
        zones.cacheDisplay(in: zones.bounds, to: bitmap)
        let points = [
            (0, 0),
            (bitmap.pixelsWide / 2, bitmap.pixelsHigh / 2),
            (bitmap.pixelsWide - 1, bitmap.pixelsHigh - 1),
        ]
        for (x, y) in points {
            let color = try #require(bitmap.colorAt(x: x, y: y))
            #expect(color.alphaComponent > 0, "accepts \(accepts) at \(x),\(y)")
        }
    }
}

@MainActor
@Test func dropZonesAcceptTheWholePageAndRefuseWhenTold() {
    let zones = DropZoneView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800))
    let item = SidebarItemID("dragged")
    var drops: [SplitEdge] = []
    zones.onDrop = { _, edge in drops.append(edge) }
    let right = FakeDrag(item, at: NSPoint(x: 950, y: 500))
    let center = FakeDrag(item, at: NSPoint(x: 500, y: 500))

    #expect(zones.draggingEntered(right) == .move)
    #expect(zones.hovered == .right)
    #expect(zones.performDragOperation(right))
    #expect(zones.hovered == nil)
    #expect(zones.draggingUpdated(center) == .move)
    #expect(zones.performDragOperation(center))
    #expect(drops == [.right, .right])

    zones.acceptsDrops = false
    #expect(zones.draggingEntered(right) == [])
    #expect(!zones.performDragOperation(right))
    #expect(drops == [.right, .right])
}

/// The overlay covers the page for every tab drag; it only takes drops that can split.
@MainActor
@Test func dragsShowDropZonesOverThePage() async throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let overlays = OverlayHost()
    overlays.attach(to: window) { NSRect(x: 0, y: 0, width: 1000, height: 800) }
    let harness = try await Harness(overlays: overlays)
    let dragged = try await harness.open("dragged.example")
    harness.tabs.activeTab?.view.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
    let overlayID = SplitViewComponents.dropOverlayID

    // The only tab has nothing to split with, but its own page must not take the drop.
    NotificationCenter.default.post(name: SidebarDrag.began, object: dragged.rawValue)
    #expect((overlays.panel(overlayID)?.contentView as? DropZoneView)?.acceptsDrops == false)
    NotificationCenter.default.post(name: SidebarDrag.ended, object: nil)

    let active = try await harness.open("active.example")
    harness.tabs.activeTab?.view.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)

    NotificationCenter.default.post(name: SidebarDrag.began, object: dragged.rawValue)
    let panel = try #require(overlays.panel(overlayID))
    #expect(!panel.ignoresMouseEvents)
    #expect((panel.contentView as? DropZoneView)?.acceptsDrops == true)
    NotificationCenter.default.post(name: SidebarDrag.ended, object: nil)
    #expect(!overlays.isShowing(overlayID), "no tint remains")

    // The active tab splits with the most recent other one.
    NotificationCenter.default.post(name: SidebarDrag.began, object: active.rawValue)
    #expect((overlays.panel(overlayID)?.contentView as? DropZoneView)?.acceptsDrops == true)
    NotificationCenter.default.post(name: SidebarDrag.ended, object: nil)

    // Dropping on the right edge splits the page and removes the overlay.
    NotificationCenter.default.post(name: SidebarDrag.began, object: dragged.rawValue)
    let zones = try #require(overlays.panel(overlayID)?.contentView as? DropZoneView)
    #expect(zones.performDragOperation(FakeDrag(dragged, at: NSPoint(x: 950, y: 500))))
    #expect(!overlays.isShowing(overlayID))
    await harness.waitFor { harness.tabs.activeItemID == dragged }
    let split = try #require(harness.splits().first)
    #expect(harness.controller.panes(of: split.id).map(\.id) == [active, dragged])
    harness.tabs.stop()
}

/// A split in a background window on another space keeps its panes when focus moves away.
@MainActor
@Test func aSplitStaysWholeInABackgroundWindow() async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    let left = try await harness.open("left.example")
    let right = try await harness.open("right.example")
    let splitID = try #require(await harness.controller.drop(right, on: left, edge: .right))
    let first = tabs.currentSession
    let work = try await harness.store.createSpace(name: "Work")
    let second = await tabs.makeSession(showing: work.id)
    tabs.makeCurrent(second)
    #expect(harness.components.pageView(for: right) == nil, "the focused window's space has no such split")
    let page = tabs.reading(first) { harness.registry.pageContent?(right) }
    #expect((page as? SplitContainerView)?.splitID == splitID)
    #expect((page as? SplitContainerView)?.panes.map(\.id) == [left, right])
    tabs.refreshPageGroup()
    #expect(first.visibleItemIDs == [left, right])
    tabs.stop()
}
