import AppKit
import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import LittleArc
import Testing

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
private struct Harness {
    let store: BrowserStore
    let tabs: TabManager
    let registry = FeatureRegistry()
    let components: LittleArcComponents

    init() async throws {
        store = try BrowserStore.inMemory()
        tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-little"))
        components = LittleArcComponents(tabs: tabs, overlays: nil)
        components.install(in: registry)
        await tabs.start()
        await components.loadSettings()
    }

    var space: SpaceID { tabs.activeSpaceID ?? SpaceID("") }
}

@Test func peekIsForCrossSiteClicksFromPinnedTabsAndFavorites() {
    #expect(PeekPolicy.site(URL(string: "https://mail.google.com/x")) == "google.com")
    #expect(PeekPolicy.site(URL(string: "https://www.bbc.co.uk/news")) == "bbc.co.uk")
    #expect(PeekPolicy.site(URL(string: "https://github.com")) == "github.com")
    #expect(PeekPolicy.site(URL(string: "http://127.0.0.1:8080/")) == "127.0.0.1")

    let gmail = URL(string: "https://mail.google.com/mail/u/0")
    let other = URL(string: "https://news.example.com/story")!
    let sameSite = URL(string: "https://docs.google.com/document/1")!
    #expect(PeekPolicy.shouldPeek(from: gmail, to: other, userGesture: true, isRedirect: false, isPinnedOrFavorite: true))
    #expect(!PeekPolicy.shouldPeek(from: gmail, to: sameSite, userGesture: true, isRedirect: false,
                                   isPinnedOrFavorite: true))
    #expect(!PeekPolicy.shouldPeek(from: gmail, to: other, userGesture: true, isRedirect: false,
                                   isPinnedOrFavorite: false))
    #expect(!PeekPolicy.shouldPeek(from: gmail, to: other, userGesture: false, isRedirect: false,
                                   isPinnedOrFavorite: true))
    #expect(!PeekPolicy.shouldPeek(from: gmail, to: other, userGesture: true, isRedirect: true,
                                   isPinnedOrFavorite: true))
    #expect(!PeekPolicy.shouldPeek(from: gmail, to: URL(string: "mailto:a@b.c")!, userGesture: true,
                                   isRedirect: false, isPinnedOrFavorite: true))
    #expect(PeekView.cardFrame(in: CGSize(width: 1000, height: 800)) == CGRect(x: 75, y: 60, width: 850, height: 680))
}

@MainActor
@Test func externalLinksFollowTheSetting() async throws {
    let harness = try await Harness()
    let link = ExternalLink(url: URL(string: "https://slack-link.example/")!)
    #expect(harness.registry.externalLinks.destination(for: link) == .littleArc, "Little Arc by default")
    harness.components.setTarget(.currentSpace)
    #expect(harness.registry.externalLinks.destination(for: link) == .currentSpace)
    harness.components.setTarget(.space(harness.space))
    #expect(harness.registry.externalLinks.destination(for: link) == .space(harness.space))
    // An Air Traffic Control rule (lower order) wins over the default.
    harness.registry.externalLinks.register("air-traffic", order: 10) { _ in .littleArc }
    #expect(harness.registry.externalLinks.destination(for: link) == .littleArc)

    // The setting persists.
    try await Task.sleep(for: .milliseconds(50))
    let saved = try await harness.store.setting(ExternalLinkTarget.settingKey, as: ExternalLinkTarget.self)
    #expect(saved == .space(harness.space))
    #expect(harness.registry.commands.command("littleArc.new")?.shortcut
            == KeyboardShortcut("n", modifiers: [.command, .option]))
    #expect(harness.registry.shortcuts.conflicts.isEmpty)
    harness.tabs.stop()
}

/// Acceptance (model level): a link from another app opens Little Arc and
/// moves into the space; closing a Little Arc archives its page.
@MainActor
@Test func littleArcMovesIntoTheSpaceOrArchivesOnClose() async throws {
    let harness = try await Harness()
    let controller = try #require(harness.components.open(URL(string: "https://slack-link.example/thread")!))
    #expect(harness.components.windows.count == 1)
    #expect(controller.window?.frame.size == LittleArcWindowController.size)
    #expect(controller.window?.level == .floating)
    #expect(harness.tabs.contents.flattened.isEmpty, "Little Arc pages are not in the sidebar")

    controller.moveToSpace(nil)
    await waitFor { harness.tabs.contents.flattened.count == 1 }
    let moved = try #require(harness.tabs.contents.flattened.first)
    #expect(moved.currentURL?.contains("slack-link.example/thread") == true)
    #expect(harness.tabs.activeItemID == moved.id)
    #expect(harness.tabs.liveTab(for: moved.id) === controller.tab)
    #expect(harness.components.windows.isEmpty)

    let second = try #require(harness.components.open(URL(string: "https://mail-link.example/")!))
    second.window?.close()
    for _ in 0..<100 where (try await harness.store.archiveEntries()).isEmpty {
        try await Task.sleep(for: .milliseconds(10))
    }
    let entry = try #require(try await harness.store.archiveEntries().first)
    #expect(entry.url.contains("mail-link.example"))
    #expect(harness.tabs.contents.flattened.count == 1, "the archived page does not stay in the sidebar")

    // ⌥⌘N: an empty Little Arc.
    let empty = try #require(harness.components.open(nil))
    #expect(empty.tab.state.url == nil)
    empty.window?.close()
    harness.tabs.stop()
}

@MainActor
@Test func crossSiteLinksInPinnedTabsOpenInPeek() async throws {
    let harness = try await Harness()
    let gmailID = try #require(await harness.tabs.openTab(URL(string: "https://mail.google.com/")!))
    try await harness.store.pin(gmailID)
    await waitFor { harness.tabs.item(gmailID)?.section == .pinned }
    let gmail = try #require(harness.tabs.liveTab(for: gmailID) as? FakeTab)

    #expect(gmail.simulateNavigation(to: URL(string: "https://mail.google.com/inbox")!) == .allow)
    #expect(gmail.simulateNavigation(to: URL(string: "https://news.example/story")!) == .cancel)
    let peek = try #require(harness.components.peek)
    #expect(peek.tab.state.url?.host() == "news.example")
    #expect(harness.tabs.contents.flattened.count == 1)

    // "Open as Tab" moves it into the space.
    harness.components.closePeek(adopting: true)
    #expect(harness.components.peek == nil)
    await waitFor { harness.tabs.contents.flattened.count == 2 }
    #expect(harness.tabs.contents.flattened.contains { $0.currentURL?.contains("news.example") == true })

    // Today tabs navigate normally; Peek can be turned off.
    let todayID = try #require(await harness.tabs.openTab(URL(string: "https://today.example/")!))
    let today = try #require(harness.tabs.liveTab(for: todayID) as? FakeTab)
    #expect(today.simulateNavigation(to: URL(string: "https://elsewhere.example/")!) == .allow)
    harness.components.setPeekEnabled(false)
    await harness.tabs.activate(gmailID)
    #expect(gmail.simulateNavigation(to: URL(string: "https://news.example/other")!) == .allow)
    harness.tabs.stop()
}
