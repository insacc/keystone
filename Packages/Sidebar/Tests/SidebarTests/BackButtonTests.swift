import AppKit
import AppShell
import BrowserCore
@testable import DesignSystem
import EngineKit
@testable import Sidebar
import SwiftUI
import Testing

@MainActor
private func makeTab() throws -> FakeTab {
    let engine = FakeEngine()
    try engine.start(EngineConfig(rootStorageURL: URL(fileURLWithPath: "/tmp/ks-back-button")))
    let profile = engine.makeProfile(id: "p1", storageURL: URL(fileURLWithPath: "/tmp/ks-back-button/p1"))
    return try #require(profile.makeTab(url: URL(string: "about:page0"), options: TabOptions()) as? FakeTab)
}

@MainActor
@Test func backMenuListsTheNearestPagesAndGoesStraightToTheChosenOne() async throws {
    let tab = try makeTab()
    for page in 1...12 { tab.load(try #require(URL(string: "about:page\(page)"))) }

    let menu = BackButton.Coordinator.menu(for: await tab.backHistory(), in: tab)
    #expect(menu.items.map(\.toolTip) == (2...11).reversed().map { "about:page\($0)" })
    #expect(menu.items.allSatisfy { $0.isEnabled && $0.image?.size == NSSize(width: 16, height: 16) })

    menu.performActionForItem(at: 3)
    #expect(tab.state.url?.absoluteString == "about:page8")
    #expect(tab.state.canGoForward)
}

@MainActor
@Test func backMenuFallsBackToTheURLAndShortensLongTitles() throws {
    let tab = try makeTab()
    let url = try #require(URL(string: "about:untitled"))
    let limit = BackButton.Coordinator.maximumTitleLength
    let menu = BackButton.Coordinator.menu(for: [
        NavigationEntry(id: 0, url: url, title: ""),
        NavigationEntry(id: 1, url: url, title: String(repeating: "a", count: limit)),
        NavigationEntry(id: 2, url: url, title: String(repeating: "a", count: limit + 1)),
    ], in: tab)
    #expect(menu.items.map(\.title) == [
        "about:untitled",
        String(repeating: "a", count: limit),
        String(repeating: "a", count: limit) + "\u{2026}",
    ])
}

/// The header in a window that is never shown, with one tab open on "about:page0".
@MainActor
private struct HeaderHarness {
    let tabs: TabManager
    let window: NSWindow
    let button: ChromeButton

    init() async throws {
        let root = URL(fileURLWithPath: "/tmp/ks-back-button-header")
        let engine = FakeEngine()
        try engine.start(EngineConfig(rootStorageURL: root))
        tabs = TabManager(store: try BrowserStore.inMemory(), engine: engine, engineStorageRoot: root)
        await tabs.start()
        _ = await tabs.openTab(try #require(URL(string: "about:page0")))
        let header = NSHostingView(rootView: SidebarHeader(tabs: tabs, address: AddressBarModel()))
        header.safeAreaRegions = []
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 80), styleMask: .borderless,
                          backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = header
        header.layoutSubtreeIfNeeded()
        button = try #require(Self.backButton(in: header))
    }

    private static func backButton(in view: NSView) -> ChromeButton? {
        (view as? ChromeButton) ?? view.subviews.lazy.compactMap(backButton).first
    }

    /// Waits for SwiftUI to give the button this enabled state.
    func waitForEnabled(_ isEnabled: Bool) async throws -> Bool {
        for _ in 0..<100 where button.isEnabled != isEnabled {
            try await Task.sleep(for: .milliseconds(20))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        return button.isEnabled == isEnabled
    }
}

@MainActor
@Test func backIsEnabledOnlyWhileTheActiveTabCanGoBack() async throws {
    let harness = try await HeaderHarness()
    defer { harness.tabs.stop() }
    #expect(try await harness.waitForEnabled(false))
    harness.button.setHovered(true)
    #expect(harness.button.washOpacity == 0)

    // Navigating in the same tab must reach the header too.
    harness.tabs.activeTab?.load(try #require(URL(string: "about:page1")))
    #expect(try await harness.waitForEnabled(true))
    #expect(harness.button.symbol == "arrow.left")
    #expect(harness.button.contentTintColor == .secondaryLabelColor)
    #expect(harness.button.washOpacity == Interaction.hoverOpacity)

    harness.tabs.activeTab?.goBack()
    #expect(try await harness.waitForEnabled(false))
    #expect(harness.button.contentTintColor == .secondaryLabelColor, "disabled only dims, in the same colour")

    harness.tabs.activeTab?.goForward()
    #expect(try await harness.waitForEnabled(true))
    _ = await harness.tabs.openTab(try #require(URL(string: "about:other")))
    #expect(try await harness.waitForEnabled(false))
}

@MainActor
@Test func backIsTheSameSizeAsTheButtonsBesideIt() async throws {
    let harness = try await HeaderHarness()
    defer { harness.tabs.stop() }
    #expect(harness.button.frame.size == ChromeIconButton.defaultSize, "insets \(harness.button.alignmentRectInsets)")
}
