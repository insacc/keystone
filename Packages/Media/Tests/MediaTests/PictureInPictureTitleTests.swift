import AppKit
import BrowserCore
@testable import Media
import Testing

@MainActor
private struct FloatingVideo {
    let harness: Harness
    let window: NSWindow
    var title: PictureInPictureTitle { harness.media.pipTitle }
    var mask: PictureInPictureTitleMask { harness.media.pipTitleMask }

    init() async throws {
        _ = NSApplication.shared
        harness = try await Harness()
        window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 400, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.orderFrontRegardless()
        mask.attach(to: window)
        title.attach(to: window)
        title.panelStorage?.level = window.level
        mask.panel?.level = window.level
        title.panelStorage?.setFrame(NSRect(x: 106, y: 310, width: 200, height: 24), display: true)
    }

    func close() {
        title.detach()
        mask.detach()
        window.close()
        harness.tabs.stop()
    }

    /// A real click in the middle of the title. SwiftUI builds its accessibility tree only once
    /// something asks for it, so a test process can't rely on finding the button there.
    func clickTitle() throws {
        let panel = try #require(title.panelStorage)
        let content = try #require(panel.contentView)
        let middle = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
    }

    func waitForActivation(_ target: SidebarItemID) async throws {
        for _ in 0..<100 where harness.tabs.activeItemID != target {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.tabs.activeItemID == target)
    }
}

@MainActor
@Suite(.serialized)
struct PictureInPictureTitleTests {
    @Test func titleRemainsAttachedAcrossFades() async throws {
        let video = try await FloatingVideo()
        defer { video.close() }
        let panel = try #require(video.title.panelStorage)
        #expect(panel.parent === video.window)
        video.title.setShown(true)
        #expect(panel.parent === video.window)
        video.title.setShown(false)
        try await Task.sleep(for: .milliseconds(400))
        #expect(panel.parent === video.window)
        video.title.setShown(true)
        #expect(panel.parent === video.window)
    }

    @Test func titleAcceptsClicksOnlyWhileShown() async throws {
        let video = try await FloatingVideo()
        defer { video.close() }
        let panel = try #require(video.title.panelStorage)
        #expect(panel.ignoresMouseEvents)
        video.title.setShown(true)
        #expect(!panel.ignoresMouseEvents)
        video.title.setShown(false)
        #expect(panel.ignoresMouseEvents)
    }

    @Test func pointerRecognizesOnlyShownTitle() async throws {
        let video = try await FloatingVideo()
        defer { video.close() }
        let frame = try #require(video.title.panelStorage).frame
        let point = NSPoint(x: frame.midX, y: frame.midY)
        video.title.setShown(true)
        #expect(video.mask.pointerIsOverSiblingPanel(at: point))
        #expect(!video.mask.pointerIsOverSiblingPanel(at: .zero))
        video.title.setShown(false)
        #expect(!video.mask.pointerIsOverSiblingPanel(at: point))
    }

    @Test func titleOpensTabInItsSpace() async throws {
        let video = try await FloatingVideo()
        defer { video.close() }
        let harness = video.harness
        let (target, _) = try await harness.open("https://video.example/")
        let originalSpace = try #require(harness.tabs.activeSpaceID)
        let otherSpace = try await harness.shell.store.createSpace(name: "Other")
        await harness.tabs.switchToSpace(otherSpace.id)
        _ = try await harness.open("https://docs.example/")
        #expect(harness.tabs.activeSpaceID == otherSpace.id)
        video.title.setTarget(target)
        video.title.model.open()
        try await video.waitForActivation(target)
        #expect(harness.tabs.activeSpaceID == originalSpace)
    }

    @Test func titleActionSurvivesDetach() async throws {
        let video = try await FloatingVideo()
        defer { video.close() }
        let (target, _) = try await video.harness.open("https://video.example/")
        _ = try await video.harness.open("https://docs.example/")
        #expect(video.harness.tabs.activeItemID != target)
        video.title.setTarget(target)
        video.title.detach()
        video.title.model.open()
        try await video.waitForActivation(target)
    }

    @Test func titleOpensOnlyLatestTarget() async throws {
        let video = try await FloatingVideo()
        defer { video.close() }
        let (first, _) = try await video.harness.open("https://first.example/")
        let (second, _) = try await video.harness.open("https://second.example/")
        _ = try await video.harness.open("https://docs.example/")
        let open = video.title.onOpen
        var opened: [SidebarItemID] = []
        video.title.onOpen = { target in
            opened.append(target)
            open(target)
        }
        video.title.setTarget(first)
        video.title.model.title = "Shared video title"
        video.title.setShown(true)
        let host = try #require(video.title.panelStorage?.contentView)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()

        // Press the already rendered button without invalidating its title or favicon.
        video.title.setTarget(second)
        try video.clickTitle()
        try await video.waitForActivation(second)
        #expect(opened == [second])
    }

    @Test func bandIsOpaqueOnEntry() async throws {
        let video = try await FloatingVideo()
        defer { video.close() }
        let panel = try #require(video.mask.panel)
        #expect(panel.alphaValue == 0)
        video.mask.mouseEntered(with: NSEvent())
        #expect(panel.alphaValue == 1)
    }

    @Test func bandCoversChromiumFadeBeforeDisappearing() async throws {
        let video = try await FloatingVideo()
        defer { video.close() }
        let panel = try #require(video.mask.panel)
        video.mask.mouseEntered(with: NSEvent())
        let start = ContinuousClock.now
        video.mask.mouseExited(with: NSEvent())
        #expect(!video.mask.isMaskVisible)
        while start.duration(to: .now) < .milliseconds(250) {
            try #require(panel.alphaValue == 1)
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(panel.alphaValue == 0)
    }

    @Test func detachRemovesBothPanels() async throws {
        let video = try await FloatingVideo()
        defer { video.close() }
        let titlePanel = try #require(video.title.panelStorage)
        let band = try #require(video.mask.panel)
        video.mask.mouseEntered(with: NSEvent())
        video.title.setShown(true)
        #expect(titlePanel.isVisible && band.isVisible)
        video.title.detach()
        video.mask.detach()
        for panel in [titlePanel, band] {
            #expect(panel.parent == nil)
            #expect(!panel.isVisible)
        }
    }
}
