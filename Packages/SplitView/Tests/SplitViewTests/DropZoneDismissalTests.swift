import AppKit
@testable import AppShell
import BrowserCore
@testable import SplitView
import Testing

/// Drop zones on screen after `SidebarDrag.began`, with no `SidebarDrag.ended` following.
/// Other tests post `ended` too, so tests must not suspend between `beginDrag` and their checks.
@MainActor
private struct StuckDropZones {
    let window: NSWindow
    let overlays = OverlayHost()
    let harness: Harness
    let dragged: SidebarItemID
    let overlayID = SplitViewComponents.dropOverlayID

    init() async throws {
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        overlays.attach(to: window) { frame }
        harness = try await Harness(overlays: overlays)
        dragged = try await harness.open("dragged.example")
        _ = try await harness.open("active.example")
        harness.tabs.activeTab?.view.frame = frame
    }

    /// Starts a drag and returns the zones it put on screen.
    func beginDrag() throws -> DropZoneView {
        NotificationCenter.default.post(name: SidebarDrag.began, object: dragged.rawValue)
        return try #require(overlays.panel(overlayID)?.contentView as? DropZoneView)
    }

    func mouseDown(_ type: NSEvent.EventType, in target: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 500, y: 400), modifierFlags: [], timestamp: 0,
                                        windowNumber: target.windowNumber, context: nil, eventNumber: 0,
                                        clickCount: 1, pressure: 1))
    }
}

@MainActor
@Test(arguments: [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown])
func aClickClearsStuckDropZones(type: NSEvent.EventType) async throws {
    let stuck = try await StuckDropZones()
    let components = stuck.harness.components

    // On the leftover panel: the click is used up.
    _ = try stuck.beginDrag()
    let panel = try #require(stuck.overlays.panel(stuck.overlayID))
    #expect(components.dismissStaleDropZones(for: try stuck.mouseDown(type, in: panel)))
    #expect(!stuck.overlays.isShowing(stuck.overlayID))

    // Elsewhere (sidebar, toolbar): the zones close and the click goes on.
    _ = try stuck.beginDrag()
    #expect(!components.dismissStaleDropZones(for: try stuck.mouseDown(type, in: stuck.window)))
    #expect(!stuck.overlays.isShowing(stuck.overlayID))

    // Through the app's event dispatch: the installed click monitor does the same.
    _ = try stuck.beginDrag()
    let newPanel = try #require(stuck.overlays.panel(stuck.overlayID))
    NSApplication.shared.sendEvent(try stuck.mouseDown(type, in: newPanel))
    #expect(!stuck.overlays.isShowing(stuck.overlayID))
    stuck.harness.tabs.stop()
}

@MainActor
@Test func clicksWithoutDropZonesLeaveOtherOverlaysAlone() async throws {
    let stuck = try await StuckDropZones()
    stuck.overlays.showView("other", view: NSView(), at: .page(CGRect(x: 0, y: 0, width: 100, height: 100)),
                            options: .init(takesFocus: false, dismissOnOutsideClick: false))
    let click = try stuck.mouseDown(.leftMouseDown, in: stuck.window)
    #expect(!stuck.harness.components.dismissStaleDropZones(for: click))
    #expect(stuck.overlays.visibleIDs == ["other"])
    stuck.overlays.hideAll()
    stuck.harness.tabs.stop()
}

@MainActor
@Test func theEndOfADragClosesItsOwnDropZonesOnly() async throws {
    let stuck = try await StuckDropZones()
    let drag = FakeDrag(stuck.dragged, at: NSPoint(x: 950, y: 500))

    let older = try stuck.beginDrag()
    #expect(older.draggingEntered(drag) == .move)
    older.draggingExited(drag)
    #expect(stuck.overlays.isShowing(stuck.overlayID), "the pointer can come back during the same drag")

    let newer = try stuck.beginDrag()
    #expect(newer !== older)
    older.draggingEnded(drag)
    #expect(stuck.overlays.panel(stuck.overlayID)?.contentView === newer)

    #expect(newer.draggingEntered(drag) == .move)
    #expect(newer.hovered == .right)
    newer.draggingEnded(drag)
    #expect(newer.hovered == nil)
    #expect(!stuck.overlays.isShowing(stuck.overlayID))
    stuck.harness.tabs.stop()
}
