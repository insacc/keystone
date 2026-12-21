import AppKit
@testable import AppShell
import BrowserCore
import EngineKit
import Foundation
import Testing

@MainActor
@Test func startsInTheFirstSpaceWithNothingOpen() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    #expect(harness.tabs.activeSpace?.name == "Home")
    #expect(harness.tabs.activeTab == nil)
    #expect(harness.engine.allTabs.isEmpty)
    harness.tabs.stop()
}

@MainActor
@Test func engineTabsAreCreatedLazilyOnActivation() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let space = try #require(harness.tabs.activeSpaceID)
    let item = try await harness.store.createTab(in: space, url: siteA.absoluteString)
    await settle()
    #expect(harness.engine.allTabs.isEmpty, "nothing loads until activated")
    await harness.tabs.activate(item.id)
    let tab = try #require(harness.fake(item.id))
    #expect(tab.state.url == siteA)
    #expect(!tab.isHidden)
    #expect(harness.tabs.activeItemID == item.id)
    harness.tabs.stop()
}

@MainActor
@Test func switchingTabsKeepsPagesLoaded() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let first = try #require(await harness.tabs.openTab(siteA))
    let second = try #require(await harness.tabs.openTab(siteB))
    let tabA = try #require(harness.fake(first))
    let tabB = try #require(harness.fake(second))
    #expect(tabA.isHidden)
    #expect(!tabB.isHidden)
    tabA.load(URL(string: "https://a.example/deeper")!)

    await harness.tabs.activate(first)
    #expect(harness.fake(first) === tabA, "same engine tab, no re-creation")
    #expect(tabA.state.url?.path() == "/deeper", "no reload back to the stored URL")
    #expect(!tabA.isHidden)
    #expect(tabB.isHidden)
    #expect(harness.engine.allTabs.count == 2)
    harness.tabs.stop()
}

@MainActor
@Test func addressInputLoadsInTheActiveTabOrANewOne() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    harness.tabs.searchTemplate = "https://search.test/?q=%s"
    await harness.tabs.navigate("a.example")
    let id = try #require(harness.tabs.activeItemID)
    #expect(harness.fake(id)?.state.url?.absoluteString == "https://a.example")

    await harness.tabs.navigate("two words")
    #expect(harness.tabs.activeItemID == id)
    #expect(harness.fake(id)?.state.url?.absoluteString == "https://search.test/?q=two%20words")

    await harness.tabs.navigate("b.example", newTab: true)
    #expect(harness.tabs.activeItemID != id)
    #expect(harness.tabs.activeTab?.state.url?.host() == "b.example")
    harness.tabs.stop()
}

@MainActor
@Test func backgroundTabsOpenDirectlyBelowTheOpener() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let first = try #require(await harness.tabs.openTab(siteA))
    let opener = try #require(await harness.tabs.openTab(siteB))
    let tab = try #require(harness.fake(opener))
    tab.simulateNewTab(siteC, disposition: .background)
    await settle()

    let today = try await harness.store.contents(of: #require(harness.tabs.activeSpaceID)).today.map(\.item)
    #expect(today.map(\.currentURL) == [siteB, siteC, siteA].map(\.absoluteString))
    #expect(harness.tabs.activeItemID == opener, "background tab does not steal focus")
    let created = try #require(today.first { $0.currentURL == siteC.absoluteString })
    #expect(harness.fake(created.id)?.state.url == siteC, "background tab starts loading")
    _ = first

    tab.simulateNewTab(siteA, disposition: .foreground)
    await settle()
    #expect(harness.tabs.activeTab?.state.url == siteA)
    harness.tabs.stop()
}

@MainActor
@Test func historyPagesOpenInABackgroundTabBelowAndLeaveTheTabInPlace() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let other = try #require(await harness.tabs.openTab(siteA))
    let current = try #require(await harness.tabs.openTab(siteA))
    let tab = try #require(harness.fake(current))
    tab.load(siteB)
    tab.load(siteC)
    tab.goBack()  // on B, with A behind and C ahead

    // Nothing ahead of the newest tab: nothing opens.
    let untouched = try #require(harness.fake(other))
    await harness.tabs.openHistoryPage(.forward, of: untouched)
    await harness.tabs.openHistoryPage(.forward, of: tab)
    await harness.tabs.openHistoryPage(.back, of: tab)
    await settle()

    let today = try await harness.store.contents(of: #require(harness.tabs.activeSpaceID)).today.map(\.item)
    #expect(today.first?.id == current && today.last?.id == other)
    #expect(today.dropFirst().dropLast().map(\.currentURL) == [siteA, siteC].map(\.absoluteString),
            "each opens right below the tab, the latest first")
    #expect(harness.tabs.activeItemID == current, "the new tabs open in the background")
    #expect(tab.state.url == siteB, "the tab stays on its page")
    #expect(tab.state.canGoBack && tab.state.canGoForward)
    let opened = try #require(today.dropFirst().first)
    #expect(harness.fake(opened.id)?.state.url == siteA, "the new tab starts loading")
    harness.tabs.stop()
}

@MainActor
@Test func popupsGoToThePresenterAndCloseWithThePage() async throws {
    let harness = try TabManagerHarness()
    var presented: [(any EngineTab, PopupRequest)] = []
    var closed = 0
    harness.tabs.popupPresenter = { presented.append(($0, $1)) }
    harness.tabs.onTabClosed = { _ in closed += 1 }
    await harness.tabs.start()
    let id = try #require(await harness.tabs.openTab(siteA))
    let popup = try #require(harness.fake(id)).simulatePopup(URL(string: "https://accounts.example/o/oauth2")!,
                                                              frame: CGRect(x: 0, y: 0, width: 480, height: 600))
    #expect(presented.count == 1)
    #expect(presented.first?.1.requestedFrame?.width == 480)
    #expect(popup.delegate != nil, "popup events are handled too")
    popup.close()
    #expect(closed == 1)
    #expect(harness.tabs.activeItemID == id, "closing a popup leaves the opener alone")
    harness.tabs.stop()
}

@MainActor
@Test func tabStateFlowsIntoBrowserCoreAndHistory() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let id = try #require(await harness.tabs.openTab(siteA))
    let tab = try #require(harness.fake(id))
    await settle()  // the state stream keeps only the newest value; let the first visit through
    tab.load(URL(string: "https://a.example/page")!)
    tab.finishLoading(title: "Page A")
    tab.simulateFavicon(url: URL(string: "https://a.example/favicon.ico")!, data: nil)
    await settle()
    await harness.store.flush()

    let item = try #require(try await harness.store.item(id))
    #expect(item.currentURL == "https://a.example/page")
    #expect(item.title == "Page A")
    #expect(item.faviconURL == "https://a.example/favicon.ico")
    #expect(item.lastActiveAt == harness.clock.now)

    let profile = try #require(harness.tabs.activeSpace?.profileID)
    let history = try await harness.store.recentHistory(profile: profile)
    #expect(Set(history.map(\.url)) == ["https://a.example/", "https://a.example/page"])
    #expect(history.first { $0.url.hasSuffix("/page") }?.title == "Page A")
    harness.tabs.stop()
}

@MainActor
@Test func idleTabsUnloadExceptActiveAndAudible() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    harness.tabs.idleUnloadMinutes = 30
    let quiet = try #require(await harness.tabs.openTab(siteA))
    let music = try #require(await harness.tabs.openTab(siteB))
    let active = try #require(await harness.tabs.openTab(siteC))
    harness.fake(music)?.simulateMedia(audible: true, videoPlaying: false)

    harness.clock.advance(minutes: 10)
    #expect(harness.tabs.unloadIdleTabs().isEmpty)
    harness.clock.advance(minutes: 25)
    #expect(harness.tabs.unloadIdleTabs() == [quiet])
    #expect(harness.fake(quiet)?.state.isUnloaded == true)
    #expect(harness.fake(music)?.state.isUnloaded == false)
    #expect(harness.fake(active)?.state.isUnloaded == false)

    await harness.tabs.activate(quiet)
    #expect(harness.fake(quiet)?.state.isUnloaded == false, "restored on activation")
    #expect(harness.fake(quiet)?.state.url == siteA)

    harness.tabs.idleUnloadMinutes = 0
    harness.clock.advance(minutes: 120)
    #expect(harness.tabs.unloadIdleTabs().isEmpty, "0 disables unloading")
    harness.tabs.stop()
}

@MainActor
@Test func closingTodayTabsArchivesThemAndSelectsANeighbour() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let bottom = try #require(await harness.tabs.openTab(siteA))
    let middle = try #require(await harness.tabs.openTab(siteB))
    let top = try #require(await harness.tabs.openTab(siteC))
    await settle()
    await harness.tabs.activate(middle)
    let middleTab = try #require(harness.fake(middle))

    await harness.tabs.closeActive()
    #expect(middleTab.isClosed)
    #expect(harness.tabs.activeItemID == bottom, "the tab below takes over")
    #expect(try await harness.store.item(middle) == nil)
    let archived = try await harness.store.archiveEntries()
    #expect(archived.map(\.url) == [siteB.absoluteString])

    await harness.tabs.close(bottom)
    #expect(harness.tabs.activeItemID == top)
    await harness.tabs.close(top)
    #expect(harness.tabs.activeItemID == nil)
    #expect(harness.tabs.activeTab == nil)
    harness.tabs.stop()
}

@MainActor
@Test func closingAPinnedTabKeepsTheItem() async throws {
    let harness = try TabManagerHarness()
    await harness.tabs.start()
    let id = try #require(await harness.tabs.openTab(siteA))
    try await harness.store.pin(id)
    await settle()
    let tab = try #require(harness.fake(id))
    await harness.tabs.close(id)
    #expect(tab.isClosed)
    #expect(try await harness.store.item(id)?.section == .pinned)
    #expect(try await harness.store.archiveEntries().isEmpty)
    await harness.tabs.activate(id)
    #expect(harness.fake(id)?.state.url == siteA, "re-opens from its URL")
    harness.tabs.stop()
}
