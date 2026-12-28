import AppKit
@testable import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import SwiftUI
import Testing

@MainActor
private struct SampleFeature: KeystoneFeature {
    static let id = "sample"
    func register(in registry: FeatureRegistry) {
        registry.commands.register(Command(id: "sample.hello", title: "Say Hello", menu: .tabs) {})
    }
}

@MainActor
@Test func registryRecordsInstalledFeatures() {
    let registry = FeatureRegistry()
    registry.install(SampleFeature())
    #expect(registry.installedFeatureIDs == ["sample"])
    #expect(registry.isInstalled("sample"))
    #expect(!registry.isInstalled("other"))
    #expect(registry.commands.command("sample.hello")?.title == "Say Hello")
}

@MainActor
@Test func mainWindowHidesTitleBarOverFullSizeContent() throws {
    let controller = MainWindowController()
    let window = try #require(controller.window)
    #expect(window.styleMask.contains(.fullSizeContentView))
    #expect(window.titleVisibility == .hidden)
    #expect(window.titlebarAppearsTransparent)
}

/// Settings: one toolbar tab per tab with sections, no sidebar (and so no sidebar toggle).
@MainActor
@Test func settingsShowOneToolbarTabPerPane() throws {
    let registry = SettingsPaneRegistry()
    registry.register(SettingsSection(id: "first", tab: .general, title: "First") { Text("First") })
    registry.register(SettingsSection(id: "peek", tab: .links, title: "Peek") { Text("Peek") })
    let controller = SettingsWindowController(registry: registry)
    let window = try #require(controller.window)
    #expect(controller.tabs.tabStyle == .unspecified)
    #expect(controller.tabs.tabViewItems.map(\.label) == ["General", "Links"])
    #expect(window.toolbarStyle == .preference)
    #expect(window.title == "General")
    let identifiers = window.toolbar?.items.map(\.itemIdentifier) ?? []
    #expect(identifiers.map(\.rawValue) == ["general", "links"])
    #expect(!identifiers.contains(.toggleSidebar))
    #expect(!identifiers.contains(.sidebarTrackingSeparator))

    controller.select(pane: "links")
    #expect(controller.tabs.selectedTabViewItemIndex == 1)
    #expect(window.title == "Links")
    controller.select(pane: "unknown")
    #expect(controller.tabs.selectedTabViewItemIndex == 1)
    // A tab without sections is not shown, so it cannot be selected either.
    controller.select(pane: "advanced")
    #expect(controller.tabs.selectedTabViewItemIndex == 1)
}

/// A section id opens its tab scrolled to the card, on a tab's first showing and after it.
@MainActor
@Test func settingsScrollToTheRequestedSection() async throws {
    let registry = SettingsPaneRegistry()
    registry.register(SettingsSection(id: "first", tab: .general, title: "First") { Text("First") })
    for number in 0..<8 {
        registry.register(SettingsSection(id: "card\(number)", tab: .advanced, title: "Card \(number)", order: number) {
            ForEach(0..<5, id: \.self) { Text("Row \($0)") }
        })
    }
    let controller = SettingsWindowController(registry: registry)
    let window = try #require(controller.window)  // never ordered in, so nothing shows on screen
    window.layoutIfNeeded()

    func offset(after id: String) async throws -> CGFloat {
        controller.select(pane: id)
        for _ in 0..<100 where controller.selection.focusedSectionID != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(controller.selection.focusedSectionID == nil, "\(id) was scrolled to")
        try await Task.sleep(for: .milliseconds(100))
        let content = try #require(controller.tabs.tabViewItems.last?.viewController?.view)
        return try #require(scrollView(in: content)).contentView.bounds.minY
    }
    let fourth = try await offset(after: "card4")
    #expect(controller.tabs.selectedTabViewItemIndex == 1)
    #expect(fourth > 0)
    let second = try await offset(after: "card2")
    #expect(second > 0 && second < fourth)
    controller.select(pane: "general")
    #expect(controller.selection.focusedSectionID == nil, "a tab id does not scroll")
    #expect(try await offset(after: "card4") == fourth)
}

@MainActor
private func scrollView(in view: NSView) -> NSScrollView? {
    (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
}

/// AppShell's own sections, and the ids the rest of the app opens Settings with.
@MainActor
@Test func builtInSettingsSectionsAreOnArcsTabs() throws {
    let shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-appshell"))
    let settings = shell.registry.settingsPanes
    #expect(settings.sections(in: .general).map(\.id) == ["defaultBrowser", "profileSettingsHint"])
    #expect(settings.sections(in: .profiles).map(\.id) == ["search"])
    #expect(settings.sections(in: .advanced).map(\.id) == ["startup", "inactiveTabs"])
}

/// The callout hides while Keystone is the default, and comes back when that changes elsewhere.
@MainActor
@Test func defaultBrowserStatusFollowsActivation() {
    var isDefault = false
    let status = DefaultBrowserStatus { isDefault }
    #expect(!status.isDefault)
    isDefault = true
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(status.isDefault)
    isDefault = false
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(!status.isDefault)
}

/// One card in every state: with a page, a crash notice, or nothing at all.
@MainActor
@Test func pageCardStaysTheSameInEveryState() {
    let page = PageContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    page.layoutSubtreeIfNeeded()
    let expected = page.pageFrame
    for (view, crashed) in [(nil, false), (NSView(), false), (NSView(), true)] as [(NSView?, Bool)] {
        page.show(view, crashed: crashed)
        page.layoutSubtreeIfNeeded()
        #expect(page.isCardVisible)
        #expect(page.clip.frame == expected)
        #expect(page.clip.layer?.cornerRadius == PageContainerView.cornerRadius)
    }
}

private final class OwnCardsView: NSView, DrawsOwnPageCards {}

/// Split View's panes are cards themselves; the single card returns after it.
@MainActor
@Test func pagesWithTheirOwnCardsReplaceTheSingleCard() {
    let page = PageContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    page.show(OwnCardsView(), crashed: false)
    #expect(!page.isCardVisible)
    #expect(page.clip.layer?.borderWidth == 0)
    #expect(page.clip.layer?.cornerRadius == 0)
    page.show(NSView(), crashed: false)
    #expect(page.isCardVisible)
    #expect(page.clip.layer?.borderWidth == 1)
    #expect(page.clip.layer?.cornerRadius == PageContainerView.cornerRadius)
}

/// Double-clicking the top bar follows the system setting; unset means Zoom.
@Test func titleBarDoubleClickFollowsSystemSetting() {
    #expect(TitleBarDoubleClickAction.from(preference: nil, legacyMinimize: false) == .zoom)
    #expect(TitleBarDoubleClickAction.from(preference: "Maximize", legacyMinimize: false) == .zoom)
    #expect(TitleBarDoubleClickAction.from(preference: "Fill", legacyMinimize: false) == .zoom)
    #expect(TitleBarDoubleClickAction.from(preference: "Minimize", legacyMinimize: false) == .minimize)
    #expect(TitleBarDoubleClickAction.from(preference: "None", legacyMinimize: true) == .none)
    #expect(TitleBarDoubleClickAction.from(preference: nil, legacyMinimize: true) == .minimize)
}

/// The margin above the page card is a title-bar strip, above everything else.
@MainActor
@Test func pageTopMarginIsATitleBarStrip() {
    let page = PageContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    page.layoutSubtreeIfNeeded()
    #expect(page.topBar.mouseDownCanMoveWindow)
    #expect(page.topBar.frame == NSRect(x: 0, y: 600 - PageContainerView.inset,
                                        width: 800, height: PageContainerView.inset))
    #expect(!page.topBar.frame.intersects(page.pageFrame))
    #expect(page.hitTest(NSPoint(x: 400, y: 596)) === page.topBar)
}

/// A pointer that jumps past the edge strip still counts as leaving through the left side.
@MainActor
@Test func leftEdgeExitAcceptsOnlyPointsJustLeftOfThePage() {
    let bounds = NSRect(x: 0, y: 0, width: 800, height: 600)
    for x: CGFloat in [-1, -5, -20, -50] {
        #expect(PageContainerView.isLeftEdgeExit(NSPoint(x: x, y: 300), bounds: bounds), "x = \(x)")
    }
    let rejected: [NSPoint] = [
        NSPoint(x: -51, y: 300),
        NSPoint(x: 0, y: 300),
        NSPoint(x: 400, y: 300),
        NSPoint(x: 801, y: 300),
        NSPoint(x: -5, y: 601),
        NSPoint(x: -5, y: -1),
    ]
    for point in rejected {
        #expect(!PageContainerView.isLeftEdgeExit(point, bounds: bounds), "\(point)")
    }
}

/// The farthest exit that reveals the panel is still inside the zone that keeps it open,
/// so the first pointer check does not close a panel that just opened.
@MainActor
@Test func leftExitReachStaysInsidePeekKeepOpenZone() {
    // `revealSidebar()` places the panel 4 pt in from the window's left edge, where the page starts.
    let windowMinX: CGFloat = 100
    let panelFrame = NSRect(x: windowMinX + 4, y: 104, width: 240, height: 592)
    let farthestExit = NSPoint(x: windowMinX - PageContainerView.leftExitReach, y: 400)
    #expect(PeekContainerView.keepsOpen(pointer: farthestExit, panelFrame: panelFrame))
}

/// Sidebar and page frame share one themed surface: no line between them.
@MainActor
@Test func sidebarAndPageShareOneSurface() {
    let controller = MainWindowController()
    #expect(controller.root.splitView is ChromeSplitView)
    #expect(controller.root.splitView.dividerColor == .clear)
    #expect(controller.root.page.subviews.first is NSVisualEffectView)
}

@MainActor
@Test func mainWindowOpensAtDefaultSizeAndDoesNotCollapse() throws {
    let controller = MainWindowController()
    let window = try #require(controller.window)
    window.layoutIfNeeded()
    let size = window.contentLayoutRect.size
    #expect(size.width >= Metrics.minimumWindowSize.width)
    #expect(size.height >= Metrics.minimumWindowSize.height)
}

@MainActor
@Test func trafficLightsSitInsideTheSidebar() throws {
    let controller = MainWindowController()
    let window = try #require(controller.window)
    window.layoutIfNeeded()
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
        let button = try #require(window.standardWindowButton(kind))
        let frameInWindow = button.convert(button.bounds, to: nil)
        #expect(frameInWindow.maxX < MainWindowController.sidebarWidthRange.lowerBound)
    }
}

@MainActor
@Test func sidebarUsesSavedWidthClampedToRange() throws {
    for (saved, expected) in [(300.0, 300.0), (120.0, 200.0), (900.0, 400.0)] {
        let controller = MainWindowController(sidebarWidth: saved)
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.root.view.layoutSubtreeIfNeeded()
        #expect(abs(controller.root.sidebarWidth - expected) < 1.5, "saved \(saved)")
    }
}

@MainActor
@Test func pageFloatsWithInsetAndRoundedCorners() {
    let container = PageContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    let page = NSView()
    container.show(page, crashed: false)
    container.layout()
    #expect(container.clip.frame == NSRect(x: 8, y: 8, width: 784, height: 584))
    #expect(container.clip.layer?.cornerRadius == 10)
    #expect(container.clip.layer?.masksToBounds == true)
    #expect(page.superview === container.clip)
    #expect(page.frame.size == container.clip.bounds.size)
    #expect(!container.isShowingCrash)

    container.show(page, crashed: true)
    #expect(container.isShowingCrash)

    let other = NSView()
    container.show(other, crashed: false)
    #expect(page.superview == nil)
    #expect(container.currentPageView === other)
}

/// Split View moves the shown page into a pane before its container is shown:
/// showing the container must not pull the page out again (a blank pane).
@MainActor
@Test func pageMovedIntoAPaneStaysThere() {
    let container = PageContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    let page = NSView()
    container.show(page, crashed: false)

    let split = NSView()
    split.addSubview(page)
    container.show(split, crashed: false)
    #expect(page.superview === split)
    #expect(split.superview === container.clip)

    // Separating the split brings the page back.
    container.show(page, crashed: false)
    #expect(page.superview === container.clip)
    #expect(split.superview == nil)
}

@MainActor
@Test func sidebarCollapsesAndKeepsItsWidth() throws {
    let content = NSView()
    let controller = MainWindowController(sidebarContent: content, sidebarWidth: 280)
    let window = try #require(controller.window)
    window.layoutIfNeeded()
    controller.setSidebarHidden(true, animated: false)
    controller.root.view.layoutSubtreeIfNeeded()
    #expect(controller.isSidebarHidden)
    #expect(controller.root.page.watchesLeftEdge)
    #expect(window.standardWindowButton(.closeButton)?.isHidden == true)
    #expect(abs(controller.root.sidebarWidth - 280) < 1.5, "remembered while hidden")

    let detached = controller.root.detachSidebarContent()
    #expect(detached === content)
    #expect(content.superview == nil)
    controller.root.reattachSidebarContent()
    #expect(content.superview === controller.root.sidebarContainer)

    controller.setSidebarHidden(false, animated: false)
    #expect(!controller.isSidebarHidden)
    #expect(!controller.root.page.watchesLeftEdge)
    #expect(window.standardWindowButton(.closeButton)?.isHidden == false)
}

/// The pointer may rest at the window's edge or overshoot it without closing the revealed sidebar.
@MainActor
@Test func revealedSidebarAllowsLeftOvershoot() {
    let panel = NSRect(x: 504, y: 104, width: 280, height: 592)  // in a window at (500, 100), 600 high
    func keepsOpen(_ x: CGFloat, _ y: CGFloat) -> Bool {
        PeekContainerView.keepsOpen(pointer: NSPoint(x: x, y: y), panelFrame: panel)
    }
    #expect(keepsOpen(600, 400), "inside")
    #expect(keepsOpen(500, 400), "at the window's edge")
    #expect(keepsOpen(450, 400), "overshoot")
    #expect(!keepsOpen(440, 400), "too far left")
    #expect(!keepsOpen(790, 400), "on the page")
    #expect(keepsOpen(500, 100), "bottom corner")
    #expect(keepsOpen(500, 700), "top corner")
    #expect(!keepsOpen(600, 720), "above the window")
    #expect(EdgeHoverView.width == PageContainerView.inset, "the strip fills the margin")
}

/// No exit event is needed: the panel closes even if the pointer was never inside it.
@MainActor
@Test func revealedSidebarClosesWhenPointerIsElsewhere() {
    var exits = 0
    let container = PeekContainerView(content: NSView()) { exits += 1 }
    // Far off screen and never ordered in, so the pointer is always outside.
    let window = NSWindow(contentRect: NSRect(x: -50_000, y: -50_000, width: 200, height: 200),
                          styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = container
    let deadline = Date(timeIntervalSinceNow: 5)
    while exits == 0, Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
    }
    #expect(exits > 0)

    window.contentView = nil
    let exitsWhenRemoved = exits
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    #expect(exits == exitsWhenRemoved, "the check stops with the panel")
}

@MainActor
@Test func registeredSidebarContentIsKept() {
    let registry = FeatureRegistry()
    let custom = NSView()
    registry.sidebarContent.setContent { _, _ in custom }
    #expect(registry.sidebarContent.makeContent != nil)
}
