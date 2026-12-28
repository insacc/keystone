import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit
@testable import Sidebar
import Testing

private extension GlanceHarness {
    var panel: NSPanel? { shell.overlays.panel(FavoritePreviewController.overlayID) }

    /// The card's frame in the window's content, from its top-left corner.
    func cardFrame() throws -> CGRect {
        let content = try #require(window.contentView)
        let local = window.convertFromScreen(try #require(panel).frame)
        return CGRect(x: local.minX, y: content.bounds.height - local.maxY, width: local.width, height: local.height)
    }

    func hover(_ favorite: Favorite) async {
        preview.pointerEntered(favorite)
        await waitFor { preview.shownFavorite?.id == favorite.id }
    }

    /// A left click at a point from the card's top-left corner.
    func click(x: CGFloat, y: CGFloat) async throws {
        let panel = try #require(panel)
        // Its parent window was never ordered in, so neither was the panel. This stays off screen.
        panel.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(100))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: panel.frame.height - y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)))
            // SwiftUI recognizes a click only when its two events arrive in separate turns.
            try await Task.sleep(for: .milliseconds(60))
        }
    }
}

/// One at a time: a menu or drag starting closes every card in the process.
@MainActor
@Suite(.serialized)
struct FavoritePreviewTests {
    @Test func restingOnATileOpensACardBesideTheSidebar() async throws {
        let harness = try await GlanceHarness()
        let favorite = try await harness.addFavorite("https://a.test/")
        let started = ContinuousClock.now
        harness.preview.pointerEntered(favorite)
        #expect(harness.panel == nil)
        await harness.waitFor { harness.panel != nil }
        #expect(ContinuousClock.now - started >= .milliseconds(500))

        let content = try #require(harness.window.contentView)
        let gridHost = try #require(harness.preview.gridHost)
        let grid = content.convert(gridHost.convert(gridHost.bounds, to: nil), from: nil)
        let sidebar = content.convert(harness.container.convert(harness.container.bounds, to: nil), from: nil)
        let gridTop = content.isFlipped ? grid.minY : content.bounds.height - grid.maxY
        let card = try harness.cardFrame()
        #expect(card.size == CGSize(width: 320, height: 96), "nothing is loaded")
        #expect(card.minX == sidebar.maxX + 8)
        #expect(abs(card.minY - gridTop) < 1, "level with the tile")
        #expect(harness.panel?.canBecomeKey == false, "typing still goes to the page")
        harness.finish()
    }

    @Test func leavingBeforeTheDelayOpensNothing() async throws {
        let harness = try await GlanceHarness()
        let favorite = try await harness.addFavorite("https://a.test/")
        harness.preview.pointerEntered(favorite)
        harness.preview.pointerExited(favorite)
        try await Task.sleep(for: .milliseconds(700))
        #expect(harness.panel == nil)
        harness.finish()
    }

    @Test func thePageOnScreenHasNoCard() async throws {
        let harness = try await GlanceHarness()
        let favorite = try await harness.addFavorite("https://a.test/")
        await harness.tabs.openFavorite(favorite)
        harness.preview.pointerEntered(favorite)
        try await Task.sleep(for: .milliseconds(700))
        #expect(harness.panel == nil)
        harness.finish()
    }

    @Test func theCardStaysWhileThePointerIsOnItAndSwitchesAtOnce() async throws {
        let harness = try await GlanceHarness()
        let first = try await harness.addFavorite("https://a.test/")
        let second = try await harness.addFavorite("https://b.test/")
        await harness.hover(first)

        harness.preview.pointerExited(first)
        harness.preview.cardHoverChanged(true)
        try await Task.sleep(for: .milliseconds(400))
        #expect(harness.panel != nil, "moving onto the card keeps it")

        harness.preview.cardHoverChanged(false)
        harness.preview.pointerEntered(second)
        #expect(harness.preview.shownFavorite?.id == second.id, "no delay between tiles")
        harness.preview.pointerExited(first)
        try await Task.sleep(for: .milliseconds(400))
        #expect(harness.panel != nil, "a late exit from the first tile changes nothing")

        let left = ContinuousClock.now
        harness.preview.pointerExited(second)
        #expect(harness.panel != nil)
        await harness.waitFor { harness.panel == nil }
        #expect(harness.panel == nil)
        #expect(ContinuousClock.now - left >= .milliseconds(200))
        harness.finish()
    }

    @Test func menusDragsTheLibraryAndSpacesCloseTheCard() async throws {
        let harness = try await GlanceHarness()
        let favorite = try await harness.addFavorite("https://a.test/")
        let library = harness.shell.registry.library
        library.register(LibrarySection(id: "a", title: "Section", icon: "star", order: 1) {
            LibraryPane(title: "Section", searchPrompt: "Search", query: .constant("")) {} content: {}
        })
        let space = try await harness.tabs.store.createSpace(name: "Work")
        await harness.waitFor { harness.tabs.spaces.contains { $0.id == space.id } }

        await harness.hover(favorite)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
        #expect(harness.panel == nil)
        await harness.hover(favorite)
        NotificationCenter.default.post(name: SidebarDrag.began, object: "x")
        #expect(harness.panel == nil)
        await harness.hover(favorite)
        library.show("a")
        await harness.waitFor { harness.panel == nil }
        #expect(harness.panel == nil)
        library.close()
        await harness.waitFor { harness.container.libraryView == nil }
        await harness.hover(favorite)
        await harness.tabs.switchToSpace(space.id)
        await harness.waitFor { harness.panel == nil }
        #expect(harness.panel == nil)
        harness.finish()
    }

    /// AppShell moves the sidebar into a panel of its own while it is revealed over the page.
    @Test func theCardFollowsTheSidebarIntoAnotherWindow() async throws {
        let harness = try await GlanceHarness()
        let favorite = try await harness.addFavorite("https://a.test/")
        await harness.hover(favorite)
        harness.container.removeFromSuperview()
        #expect(harness.panel == nil, "leaving its window closes the card")

        let frame = harness.window.convertToScreen(NSRect(x: 4, y: 4, width: 260, height: 600))
        let reveal = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        reveal.isReleasedWhenClosed = false
        reveal.contentView = harness.container
        reveal.layoutIfNeeded()
        await harness.hover(favorite)
        #expect(try harness.cardFrame().minX == 4 + 260 + 8)
        reveal.contentView = nil
        #expect(harness.panel == nil)
        harness.finish()
    }

    @Test func theCardGrowsWithItsContentAndStaysInsideTheWindow() async throws {
        let harness = try await GlanceHarness()
        let favorite = try await harness.addFavorite(GlanceHarness.calendarURL)
        let tab = try await harness.load(favorite, events: "[]")
        await harness.waitFor { harness.glance.knownMeetings(for: favorite) != nil }
        #expect(harness.glance.nextMeeting(for: favorite, now: .now) == nil)
        await harness.hover(favorite)
        #expect(try harness.cardFrame().height == 236 + 64, "says there are no upcoming meetings")

        let session = try #require(harness.tabs.favoriteSessionID(for: favorite.id))
        await harness.tabs.close(session)
        #expect(tab.isClosed)
        await harness.waitFor { harness.panel?.frame.height == 96 }
        #expect(harness.panel?.frame.height == 96)
        harness.preview.hide()

        harness.preview.tileFrames[favorite.id]?.origin.y = 5000
        await harness.hover(favorite)
        let height = try #require(harness.window.contentView).bounds.height
        #expect(try harness.cardFrame().maxY == height - 8)
        harness.finish()
    }

    @Test func clickingTheCardOpensTheFavorite() async throws {
        let harness = try await GlanceHarness()
        let favorite = try await harness.addFavorite("https://a.test/")
        _ = try await harness.load(favorite)
        await harness.hover(favorite)
        try await harness.click(x: 160, y: 120)
        await harness.waitFor { harness.grid.tileState(favorite) == .active }
        #expect(harness.grid.tileState(favorite) == .active)
        #expect(harness.panel == nil)
        harness.finish()
    }

    @Test func joinOpensTheMeetingInANewTab() async throws {
        let harness = try await GlanceHarness()
        let favorite = try await harness.addFavorite(GlanceHarness.calendarURL)
        let link = "https://meet.google.com/abc-defg-hij"
        _ = try await harness.load(favorite, events: try GlanceHarness.events(startingIn: 30, links: [link]))
        await harness.waitFor { harness.glance.nextMeeting(for: favorite, now: .now) != nil }
        await harness.hover(favorite)
        #expect(try harness.cardFrame().height == 300)
        try await harness.click(x: 285, y: 268)
        await harness.waitFor { harness.tabs.activeTab?.state.url?.absoluteString == link }
        #expect(harness.tabs.activeTab?.state.url?.absoluteString == link)
        let active = harness.tabs.activeItemID
        await harness.waitFor { harness.tabs.contents.today.first?.item.id == active }
        #expect(harness.tabs.contents.today.first?.item.id == active, "at the top of Today")
        #expect(harness.panel == nil)
        harness.finish()
    }
}
