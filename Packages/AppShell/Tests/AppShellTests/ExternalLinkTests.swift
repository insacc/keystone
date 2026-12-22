@testable import AppShell
import BrowserCore
import EngineKit
import Foundation
import Testing

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
@Test func externalLinkRulesRunInOrderAndFallBackToTheCurrentSpace() {
    let router = ExternalLinkRouter()
    let link = ExternalLink(url: URL(string: "https://zoom.us/j/1")!, sourceBundleID: "com.tinyspeck.slackmacgap")
    #expect(router.destination(for: link) == .currentSpace)

    router.register("quick-window", order: 1000) { _ in .quickWindow }
    #expect(router.destination(for: link) == .currentSpace, "no Quick Window presenter installed")
    var presented: [URL] = []
    router.presentQuickWindow = { presented.append($0.url) }
    #expect(router.destination(for: link) == .quickWindow)

    let work = SpaceID()
    router.register("air-traffic", order: 10) { $0.url.host() == "zoom.us" ? .space(work) : nil }
    #expect(router.ruleIDs == ["air-traffic", "quick-window"])
    #expect(router.destination(for: link) == .space(work))
    #expect(router.destination(for: ExternalLink(url: URL(string: "https://a.example")!)) == .quickWindow)
    router.unregister("air-traffic")
    #expect(router.destination(for: link) == .quickWindow)
    #expect(presented.isEmpty)
}

@Test func spaceTransitionsRoundTripThroughNotifications() {
    let transition = SpaceTransition(source: SpaceID("a"), destination: SpaceID("b"), fraction: 1.4)
    #expect(transition.fraction == 1)
    let note = Notification(name: SpaceTransition.progress, object: nil,
                            userInfo: ["from": "a", "to": "b", "fraction": 0.25])
    #expect(SpaceTransition(note) == SpaceTransition(source: SpaceID("a"), destination: SpaceID("b"), fraction: 0.25))
    #expect(SpaceTransition(Notification(name: SpaceTransition.progress)) == nil)
}

@MainActor
@Test func detachedTabsStayOutOfTheSidebarUntilAdopted() async throws {
    let store = try BrowserStore.inMemory()
    let tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-detached"))
    await tabs.start()
    let space = try #require(tabs.activeSpaceID)
    let tab = try #require(tabs.makeDetachedTab(url: URL(string: "https://mail.example/")!) as? FakeTab)
    #expect(tabs.sidebarItemID(for: tab) == nil)
    #expect(tabs.contents.flattened.isEmpty)

    // Navigation hook: nil allows, a decision wins.
    tabs.eventHooks.shouldNavigate = { _, request in request.url.host() == "blocked.example" ? .cancel : nil }
    #expect(tab.simulateNavigation(to: URL(string: "https://blocked.example/")!) == .cancel)
    #expect(tab.simulateNavigation(to: URL(string: "https://mail.example/inbox")!) == .allow)

    // New-tab hook: a feature may take the request.
    var taken: [URL] = []
    tabs.eventHooks.newTab = { url, _, _ in
        guard url.host() == "routed.example" else { return false }
        taken.append(url)
        return true
    }
    tab.simulateNewTab(URL(string: "https://routed.example/")!, disposition: .foreground)
    await waitFor { !taken.isEmpty }
    #expect(taken.count == 1)
    #expect(tabs.contents.flattened.isEmpty, "the hook opened it, AppShell did not")

    // Peek hook: only clicks, and only what the new-tab hook left.
    var peeked: [URL] = []
    tabs.eventHooks.peek = { url, _, _ in
        peeked.append(url)
        return true
    }
    let peekURL = try #require(URL(string: "https://peeked.example/"))
    await tabs.openRequested(peekURL, from: tab, disposition: .foreground, userGesture: true)
    await tabs.openRequested(try #require(URL(string: "https://routed.example/")), from: tab, disposition: .foreground,
                             userGesture: true)
    #expect(peeked == [peekURL])
    #expect(taken.count == 2)
    await tabs.openRequested(peekURL, from: tab, disposition: .background)
    #expect(peeked == [peekURL], "no click, no Peek")
    await waitFor { tabs.contents.flattened.count == 1 }
    let opened = try #require(tabs.contents.flattened.first)
    await tabs.close(opened.id)
    await waitFor { tabs.contents.flattened.isEmpty }
    tabs.eventHooks.peek = nil
    tabs.eventHooks.newTab = nil

    let id = try #require(await tabs.adopt(tab, into: space))
    await waitFor { tabs.contents.flattened.count == 1 }
    #expect(tabs.activeItemID == id)
    #expect(tabs.liveTab(for: id) === tab, "the live page moves, it does not reload")
    #expect(tabs.sidebarItemID(for: tab) == id)
    #expect(try await store.item(id)?.currentURL?.contains("mail.example/inbox") == true)
    tabs.stop()
}

@MainActor
@Test func notesActivateWithoutAnEngineTab() async throws {
    let store = try BrowserStore.inMemory()
    let tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-note"))
    await tabs.start()
    let space = try #require(tabs.activeSpaceID)
    let tab = try #require(await tabs.openTab(URL(string: "https://a.example/")!))
    let note = try await store.insertItem(SidebarItem(spaceID: space, kind: .note, section: .today, title: "Ideas",
                                                      sortKey: ""), placement: .top)
    await tabs.activate(note.id)
    #expect(tabs.activeItemID == note.id)
    #expect(tabs.activeTab == nil)
    #expect(tabs.liveTab(for: note.id) == nil)
    #expect(tabs.windowStateSnapshot.activeItemBySpace[space] == note.id)
    await tabs.activate(tab)
    #expect(tabs.activeTab != nil)
    // Closing a note's page keeps the note.
    await tabs.activate(note.id)
    await tabs.close(note.id)
    #expect(try await store.item(note.id) != nil)
    tabs.stop()
}
