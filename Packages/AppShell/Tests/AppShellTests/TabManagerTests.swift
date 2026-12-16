import AppKit
@testable import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import Foundation
import Testing

@MainActor
private final class Clock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(minutes: Double) { now = now.addingTimeInterval(minutes * 60) }
}

@MainActor
private struct Harness {
    let store: BrowserStore
    let engine = FakeEngine()
    let clock: Clock
    let tabs: TabManager

    init(store: BrowserStore? = nil, clock: Clock = Clock()) throws {
        self.clock = clock
        self.store = try store ?? BrowserStore.inMemory()
        tabs = TabManager(store: self.store, engine: engine, engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-test"),
                          now: { clock.now })
    }

    func fake(_ id: SidebarItemID?) -> FakeTab? {
        id.flatMap { tabs.liveTab(for: $0) as? FakeTab }
    }
}

/// Lets state streams and observation deliver.
@MainActor
private func settle() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(30))
    for _ in 0..<20 { await Task.yield() }
}

private let siteA = URL(string: "https://a.example/")!
private let siteB = URL(string: "https://b.example/")!
private let siteC = URL(string: "https://c.example/")!

@MainActor
@Test func startsInTheFirstSpaceWithNothingOpen() async throws {
    let harness = try Harness()
    await harness.tabs.start()
    #expect(harness.tabs.activeSpace?.name == "Home")
    #expect(harness.tabs.activeTab == nil)
    #expect(harness.engine.allTabs.isEmpty)
    harness.tabs.stop()
}

@MainActor
@Test func engineTabsAreCreatedLazilyOnActivation() async throws {
    let harness = try Harness()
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
    let harness = try Harness()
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
    let harness = try Harness()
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
    let harness = try Harness()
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
@Test func popupsGoToThePresenterAndCloseWithThePage() async throws {
    let harness = try Harness()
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
    let harness = try Harness()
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

/// Between pages, the state pairs the next page's icon URL with the last page's image.
@MainActor
@Test func liveIconsAreRememberedUnderTheirOwnURL() async throws {
    let icon = try #require(NSImage(size: NSSize(width: 1, height: 1), flipped: false) { $0.fill(); return true }.tiffRepresentation)
    // A scheme the cache never downloads, so only remembered icons are found.
    let iconA = try #require(URL(string: "test-icon://a/\(UUID().uuidString)"))
    let iconB = try #require(URL(string: "test-icon://b/\(UUID().uuidString)"))
    let harness = try Harness()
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

/// A Little Arc page that finished loading sends no further changes after it moves to the sidebar.
@MainActor
@Test func adoptedTabsKeepTheirIconAndTitle() async throws {
    let harness = try Harness()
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
@Test func idleTabsUnloadExceptActiveAndAudible() async throws {
    let harness = try Harness()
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
    let harness = try Harness()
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
    let harness = try Harness()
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

@MainActor
@Test func crashesAreReportedThroughTabState() async throws {
    let harness = try Harness()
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

@MainActor
@Test func staleTabsArchiveButTheActiveOneStays() async throws {
    let clock = Clock()
    let harness = try Harness(clock: clock)
    await harness.tabs.start()
    let old = try #require(await harness.tabs.openTab(siteA))
    let current = try #require(await harness.tabs.openTab(siteB))
    await harness.store.flush()
    clock.advance(minutes: 60 * 25)  // past the default 24 hours
    await harness.tabs.archiveStaleTabs()
    #expect(try await harness.store.item(old) == nil)
    #expect(harness.tabs.liveTab(for: old) == nil)
    #expect(try await harness.store.item(current) != nil)
    harness.tabs.stop()
}

@MainActor
@Test func tabsAndSelectionSurviveARestart() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let dbURL = directory.appendingPathComponent("keystone.sqlite")

    var selected: SidebarItemID?
    do {
        let harness = try Harness(store: BrowserStore.open(at: dbURL))
        await harness.tabs.start()
        await harness.tabs.openTab(siteA)
        selected = await harness.tabs.openTab(siteB)
        await harness.tabs.openTab(siteC, activate: false)
        await harness.tabs.activate(try #require(selected))
        harness.tabs.updateWindowGeometry(frame: CGRect(x: 10, y: 20, width: 900, height: 700), sidebarWidth: 280)
        await harness.tabs.saveNow()
        harness.tabs.stop()
    }

    let harness = try Harness(store: BrowserStore.open(at: dbURL))
    await harness.tabs.start()
    #expect(harness.tabs.contents.today.count == 3)
    #expect(harness.tabs.activeItemID == selected)
    #expect(harness.tabs.activeTab?.state.url == siteB)
    #expect(harness.engine.allTabs.count == 1, "only the selected tab is loaded after restart")
    let state = harness.tabs.windowStateSnapshot
    #expect(state.sidebarWidth == 280)
    #expect(state.frame?.width == 900)
    harness.tabs.stop()

    // "Start with a new tab": nothing is re-selected or loaded.
    try await harness.store.setSetting(SettingKeys.startup, to: StartupBehaviour.newTab)
    let fresh = try Harness(store: harness.store)
    await fresh.tabs.start()
    #expect(fresh.tabs.activeItemID == nil)
    #expect(fresh.engine.allTabs.isEmpty)
    fresh.tabs.stop()
}

@MainActor
@Test func eventHooksTakeOverPageEvents() async throws {
    let harness = try Harness()
    await harness.tabs.start()
    let id = try #require(await harness.tabs.openTab(siteA))
    let tab = try #require(harness.fake(id))
    var fullscreen: [Bool] = []
    harness.tabs.eventHooks.fullscreenChanged = { _, isFullscreen in fullscreen.append(isFullscreen) }
    harness.tabs.eventHooks.permission = { _, request in request.kinds.contains(.camera) ? .allow : nil }
    let marker = NSMenu(title: "hooked")
    harness.tabs.eventHooks.contextMenu = { _, _ in marker }
    let destination = URL(fileURLWithPath: "/tmp/hooked.bin")
    harness.tabs.eventHooks.downloadDestination = { _, _ in destination }
    var updates = 0
    harness.tabs.eventHooks.downloadUpdated = { _, _ in updates += 1 }

    var sessions: [String?] = []
    harness.tabs.eventHooks.mediaSessionChanged = { _, session in sessions.append(session?.title) }
    var console: [String] = []
    harness.tabs.eventHooks.consoleMessage = { _, message in console.append(message.message) }
    tab.simulateMedia(audible: true, videoPlaying: false,
                      session: MediaSessionInfo(title: "Song", artist: "", album: "", artworkURL: nil, isPlaying: true))
    tab.simulateMedia(audible: false, videoPlaying: false, session: nil)
    #expect(sessions == ["Song", nil])
    tab.simulateConsole("boom", level: .error)
    #expect(console == ["boom"])

    tab.simulateFullscreen(true)
    #expect(fullscreen == [true])
    #expect(await tab.simulatePermissionRequest(origin: "https://a.example", kinds: [.camera]) == .allow)
    #expect(tab.simulateContextMenu(ContextMenuParams(location: .zero)) === marker)
    let download = tab.simulateDownload(url: URL(string: "https://a.example/f.bin")!, suggestedFileName: "f.bin")
    #expect(download.destination == destination)
    download.simulateProgress(500)
    #expect(updates >= 1)
    harness.tabs.stop()
}

@MainActor
@Test func activeTabStateFollowsNavigationInTheSameTab() async throws {
    let harness = try Harness()
    await harness.tabs.start()
    #expect(harness.tabs.activeTabState == nil)
    let background = try #require(await harness.tabs.openTab(siteA))
    let active = try #require(await harness.tabs.openTab(siteA))
    await settle()
    #expect(harness.tabs.activeTabState?.url == siteA)

    await confirmation("a same-tab navigation invalidates the views reading the state") { changed in
        withObservationTracking {
            _ = harness.tabs.activeTabState
        } onChange: {
            changed()
        }
        harness.fake(active)?.load(siteB)
        await settle()
    }
    #expect(harness.tabs.activeTabState?.url == siteB)

    harness.fake(background)?.load(siteC)
    await settle()
    #expect(harness.tabs.activeTabState?.url == siteB, "another tab's navigation does not show")

    await harness.tabs.activate(background)
    #expect(harness.tabs.activeTabState?.url == siteC)
    harness.tabs.stop()
}
