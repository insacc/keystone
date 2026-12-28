import AppShell
@testable import Archive
import BrowserCore
import EngineKit
import Foundation
import SwiftUI
import Testing

/// Shared by the store (any thread) and TabManager.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { current } }
    func advance(minutes: Double) { lock.withLock { current = current.addingTimeInterval(minutes * 60) } }
}

@MainActor
private struct Harness {
    let clock = Clock()
    let store: BrowserStore
    let tabs: TabManager
    let components: ArchiveComponents
    var archiver: AutoArchiver { components.archiver }

    init() async throws {
        let clock = clock
        store = try BrowserStore.inMemory(now: { clock.now })
        tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-archive"),
                          now: { clock.now })
        components = ArchiveComponents(tabs: tabs)
        components.archiver.now = { clock.now }
        await tabs.start()
    }

    func open(_ url: String, activate: Bool = true) async throws -> SidebarItemID {
        try #require(await tabs.openTab(URL(string: url)!, activate: activate))
    }
}

@Test func policyArchivesOnlyIdleTodayTabs() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let hour: TimeInterval = 3600
    func candidate(_ id: String, _ section: SidebarItem.Section = .today, kind: SidebarItem.Kind = .tab,
                   idle: TimeInterval, limit: TimeInterval? = 24 * hour) -> ArchivePolicy.Candidate {
        .init(id: SidebarItemID(id), section: section, kind: kind, lastUsed: now.addingTimeInterval(-idle), limit: limit)
    }
    let due = ArchivePolicy.due([
        candidate("old", idle: 25 * hour),
        candidate("fresh", idle: 23 * hour),
        candidate("pinned", .pinned, idle: 100 * hour),
        candidate("folder", kind: .folder, idle: 100 * hour),
        candidate("never", idle: 1000 * hour, limit: nil),
        candidate("playing", idle: 100 * hour),
    ], now: now, protected: [SidebarItemID("playing")])
    #expect(due == [SidebarItemID("old")])

    // Splits are one unit: panes never go alone; the split's last use is its freshest pane.
    let space = SpaceID()
    let split = SidebarItem(spaceID: space, kind: .split, section: .today, sortKey: "a",
                            lastActiveAt: now.addingTimeInterval(-100 * hour), createdAt: now)
    let stale = SidebarItem(spaceID: space, parentID: split.id, kind: .tab, section: .today, sortKey: "b",
                            lastActiveAt: now.addingTimeInterval(-100 * hour), createdAt: now)
    let fresh = SidebarItem(spaceID: space, parentID: split.id, kind: .tab, section: .today, sortKey: "c",
                            lastActiveAt: now.addingTimeInterval(-hour), createdAt: now)
    let splitCandidates = ArchivePolicy.candidates([split, stale, fresh], limit: 24 * hour)
    #expect(splitCandidates.map(\.id) == [split.id])
    #expect(ArchivePolicy.due(splitCandidates, now: now, protected: []).isEmpty, "a pane was used recently")
    let idleSplit = ArchivePolicy.candidates([split, stale], limit: 24 * hour)
    #expect(ArchivePolicy.due(idleSplit, now: now, protected: []) == [split.id])
    #expect(ArchiveInterval.closest(to: 24) == .day)
    #expect(ArchiveInterval.closest(to: 200) == .week)
    #expect(ArchiveInterval.closest(to: nil) == .never)
    #expect(ArchiveInterval.never.hours == nil)
}

/// The acceptance check: with the debug interval at 1 minute, idle Today tabs
/// go to the archive, pinned ones stay, and restoring works.
@MainActor
@Test func idleTodayTabsMoveToTheArchiveAndRestore() async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    harness.archiver.setDebugMinutes(1)
    let idle = try await harness.open("https://idle.example/")
    let pinned = try await harness.open("https://pinned.example/")
    try await harness.store.pin(pinned)
    let playing = try await harness.open("https://music.example/")
    (tabs.liveTab(for: playing) as? FakeTab)?.simulateMedia(audible: true, videoPlaying: false)
    let active = try await harness.open("https://active.example/")
    for _ in 0..<50 where tabs.tabStates[playing]?.isAudible != true { try await Task.sleep(for: .milliseconds(10)) }

    harness.clock.advance(minutes: 0.5)
    #expect(await harness.archiver.runOnce().isEmpty, "not idle long enough")
    harness.clock.advance(minutes: 1)
    let archived = await harness.archiver.runOnce()
    #expect(archived == [idle])
    #expect(tabs.liveTab(for: idle) == nil)
    let space = try #require(tabs.activeSpaceID)
    let items = Set(try await harness.store.items(in: space).map(\.id))
    #expect(items == [pinned, playing, active])
    let entry = try #require(try await harness.store.archiveEntries().first)
    #expect(entry.reason == .auto)

    // Restore from the Library: back at the top of Today, shown.
    let model = ArchiveModel(tabs: tabs)
    model.now = { harness.clock.now }
    await model.reload()
    #expect(model.count == 1)
    #expect(model.days.first?.spaces.first?.spaceName == "Home")
    await model.restore(entry)
    #expect(tabs.activeTab?.state.url?.host() == "idle.example")
    #expect(try await harness.store.archiveEntries().isEmpty)
    let today = tabs.contents.flattened.filter { $0.section == .today }
    #expect(today.first?.currentURL?.contains("idle.example") == true, "top of Today")

    // Back to the spaces' own setting (24 hours by default).
    harness.archiver.setDebugMinutes(nil)
    harness.clock.advance(minutes: 60)
    #expect(await harness.archiver.runOnce().isEmpty)
    await harness.archiver.setInterval(.never, for: space)
    harness.clock.advance(minutes: 60 * 48)
    #expect(await harness.archiver.runOnce().isEmpty, "never")
    tabs.stop()
}

/// Time on screen counts as use: the limit starts when the tab is left, not when it was opened.
@MainActor
@Test func tabKeptOnScreenIsIdleOnlyAfterLeavingIt() async throws {
    let harness = try await Harness()
    harness.archiver.setDebugMinutes(1)
    let other = try await harness.open("https://other.example/")
    let watched = try await harness.open("https://watched.example/")
    try await harness.store.pin(other)
    harness.clock.advance(minutes: 3)
    await harness.tabs.activate(other)
    #expect(await harness.archiver.runOnce().isEmpty, "just left the screen")
    harness.clock.advance(minutes: 1.5)
    #expect(await harness.archiver.runOnce() == [watched])
    harness.tabs.stop()
}

/// The launch sweep runs before TabManager has restored the selection.
@MainActor
@Test func launchSweepKeepsTheRememberedTab() async throws {
    let harness = try await Harness()
    let idle = try await harness.open("https://idle.example/")
    let last = try await harness.open("https://last.example/")
    await harness.tabs.saveNow()
    harness.tabs.stop()
    harness.clock.advance(minutes: 60 * 25)

    let clock = harness.clock
    let relaunched = TabManager(store: harness.store, engine: FakeEngine(),
                                engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-archive"), now: { clock.now })
    let archiver = AutoArchiver(tabs: relaunched)
    archiver.now = { clock.now }
    #expect(relaunched.activeItemID == nil)
    #expect(await archiver.runOnce() == [idle])
    await relaunched.start()
    #expect(relaunched.activeItemID == last)
    relaunched.stop()
}

@MainActor
@Test func savedDebugIntervalIsIgnoredAndRemoved() async throws {
    let harness = try await Harness()
    try await harness.store.setSetting(AutoArchiver.debugMinutesKey, to: 1)
    await harness.archiver.load()
    #expect(harness.archiver.debugMinutes == nil)
    #expect(try await harness.store.setting(AutoArchiver.debugMinutesKey, as: Int.self) == nil)
    harness.tabs.stop()
}

@MainActor
@Test func allSpacesSetterChangesEverySpace() async throws {
    let harness = try await Harness()
    let work = try await harness.store.createSpace(name: "Work")
    await harness.archiver.setInterval(.never, for: work.id)
    await harness.archiver.setIntervalForAllSpaces(.week)
    #expect(try await harness.store.spaces().map(\.archiveAfterHours) == [168, 168])
    harness.tabs.stop()
}

@MainActor
@Test func newSpacesTakeOverTheSharedArchiveLimit() async throws {
    let store = try BrowserStore.inMemory()
    let home = try #require(try await store.spaces().first)
    try await store.updateSpace(home.id) { $0.archiveAfterHours = 168 }
    let work = try await store.createSpace(name: "Work")
    #expect(work.archiveAfterHours == 168)
    #expect(try await store.space(work.id)?.archiveAfterHours == 168)

    try await store.updateSpace(work.id) { $0.archiveAfterHours = nil }
    #expect(try await store.createSpace(name: "Mixed").archiveAfterHours == 24, "limits differ: the default")

    for space in try await store.spaces() { try await store.updateSpace(space.id) { $0.archiveAfterHours = nil } }
    #expect(try await store.createSpace(name: "Never").archiveAfterHours == nil)
}

@MainActor
@Test func archiveListSearchesDeletesAndPurges() async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    let old = try await harness.open("https://old.example/")
    await tabs.close(old)
    harness.clock.advance(minutes: 60 * 24 * 40)
    let recent = try await harness.open("https://recent.example/")
    await tabs.close(recent)
    let other = try await harness.open("https://other.example/")
    await tabs.close(other)

    let model = ArchiveModel(tabs: tabs)
    model.now = { harness.clock.now }
    await model.reload()
    #expect(model.count == 3)
    #expect(model.days.count == 2)
    let groups = model.days.flatMap(\.spaces)
    #expect(Set(groups.map(\.spaceName)) == ["Home"])
    #expect(Set(groups.map(\.id)).count == 2, "one space on two days needs two ids, or its second heading disappears")
    #expect(model.title(for: try #require(model.days.first).date) == "Today")
    model.query = "recent"
    #expect(model.count == 1)
    model.query = ""
    #expect(await model.purgeOld() == 1)
    #expect(model.count == 2)
    let entry = try #require(model.days.first?.spaces.first?.entries.first)
    await model.delete(entry)
    #expect(model.count == 1)
    tabs.stop()
}

@MainActor
@Test func registersCommandsSettingsAndArchivedResults() async throws {
    let harness = try await Harness()
    let registry = FeatureRegistry()
    harness.components.install(in: registry)
    #expect(registry.commands.command("archive.show") != nil)
    #expect(registry.library.sections.map(\.id) == ["archive"])
    registry.library.register(LibrarySection(id: "other", title: "Other", icon: "star", order: 1) { EmptyView() })
    registry.commands.perform("library.show")
    #expect(registry.library.isPresented)
    #expect(registry.library.selectedID == "archive", "the first open shows the archive")
    registry.library.show("other")
    registry.library.close()
    registry.commands.perform("library.show")
    #expect(registry.library.selectedID == "other", "later ones the last section used")
    registry.commands.perform("archive.show")
    #expect(registry.library.selectedID == "archive")
    #expect(registry.settingsPanes.sections.contains { $0.id == "archive" && $0.tab == .profiles })
    #expect(registry.commandBarProviders.providers.map(\.title) == ["Archived"])
    #expect(registry.shortcuts.conflicts.isEmpty)

    let id = try await harness.open("https://gadget.example/")
    await harness.tabs.close(id)
    let items = await harness.components.commandBarItems()
    #expect(items.map(\.url) == ["https://gadget.example/"])
    items.first?.action()
    for _ in 0..<50 where harness.tabs.activeTab == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(harness.tabs.activeTab?.state.url?.host() == "gadget.example")

    harness.components.archiver.start()
    #expect(!harness.tabs.archivesStaleTabsAutomatically, "Archive owns the schedule")
    harness.components.archiver.stop()
    harness.tabs.stop()

    let plain = FeatureRegistry()
    plain.install(ArchiveFeature())
    #expect(plain.installedFeatureIDs == [ArchiveFeature.id])
}

/// The tab selected in a background window is in use too.
@MainActor
@Test func tabsActiveInAnyWindowAreNotArchived() async throws {
    let harness = try await Harness()
    harness.archiver.setDebugMinutes(1)
    let tabs = harness.tabs
    let background = try await harness.open("https://background.example/")
    let second = await tabs.makeSession(showing: tabs.activeSpaceID)
    tabs.makeCurrent(second)
    let idle = try await harness.open("https://idle.example/", activate: false)
    let focused = try await harness.open("https://focused.example/")
    harness.clock.advance(minutes: 5)
    #expect(harness.archiver.protected == [background, focused])
    #expect(await harness.archiver.runOnce() == [idle])
    tabs.stop()
}
