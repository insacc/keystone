@testable import AppShell
import BrowserCore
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
        tabs = TabManager(store: self.store, engine: engine,
                          engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-persistence"),
                          now: { clock.now })
    }
}

private let siteA = URL(string: "https://a.example/")!
private let siteB = URL(string: "https://b.example/")!
private let siteC = URL(string: "https://c.example/")!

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
