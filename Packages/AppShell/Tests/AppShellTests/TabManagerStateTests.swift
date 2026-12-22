import AppKit
@testable import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import Foundation
import Testing

// How page state (icon, title, address, crashes) reaches the manager and the store.

/// Between pages, the state pairs the next page's icon URL with the last page's image.
@MainActor
@Test func liveIconsAreRememberedUnderTheirOwnURL() async throws {
    let icon = try #require(NSImage(size: NSSize(width: 1, height: 1), flipped: false) { $0.fill(); return true }.tiffRepresentation)
    // A scheme the cache never downloads, so only remembered icons are found.
    let iconA = try #require(URL(string: "test-icon://a/\(UUID().uuidString)"))
    let iconB = try #require(URL(string: "test-icon://b/\(UUID().uuidString)"))
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let id = try #require(await harness.tabs.openTab(siteA))
    let tab = try #require(harness.fake(id))
    await settle()
    tab.simulateFavicon(url: iconA, data: icon)
    await settle()
    #expect(FaviconCache.shared.image(for: iconA.absoluteString) != nil)
    tab.simulateFavicon(url: iconB, data: icon)
    await settle()
    #expect(FaviconCache.shared.image(for: iconB.absoluteString) == nil, "still the last page's image")
    harness.tabs.stop()
}

/// A Quick Window page that finished loading sends no further changes after it moves to the sidebar.
@MainActor
@Test func adoptedTabsKeepTheirIconAndTitle() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let space = try #require(harness.tabs.activeSpaceID)
    let tab = try #require(harness.tabs.makeDetachedTab(url: siteA) as? FakeTab)
    tab.finishLoading(title: "Page A")
    tab.simulateFavicon(url: try #require(URL(string: "https://cdn.example/icon.png")), data: nil)

    let id = try #require(await harness.tabs.adopt(tab, into: space))
    await settle()
    await harness.store.flush()

    let item = try #require(try await harness.store.item(id))
    #expect(item.currentURL == siteA.absoluteString)
    #expect(item.title == "Page A")
    #expect(item.faviconURL == "https://cdn.example/icon.png")
    harness.tabs.stop()
}

@MainActor
@Test func crashesAreReportedThroughTabState() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let id = try #require(await harness.tabs.openTab(siteA))
    harness.fake(id)?.simulateCrash()
    await settle()
    #expect(harness.tabs.tabStates[id]?.isCrashed == true)
    harness.fake(id)?.reload()
    await settle()
    #expect(harness.tabs.tabStates[id]?.isCrashed == false)
    harness.tabs.stop()
}
