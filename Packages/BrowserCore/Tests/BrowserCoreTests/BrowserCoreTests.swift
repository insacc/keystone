@testable import BrowserCore
import Foundation
import GRDB
import Testing

@Test func sortKeysSortBetweenTheirNeighbours() {
    let first = SortKey.between(nil, nil)
    let after = SortKey.between(first, nil)
    let before = SortKey.between(nil, first)
    let middle = SortKey.between(first, after)
    #expect(before < first && first < middle && middle < after)
}

@Test func sortKeysSurviveManyRandomInsertions() {
    var keys: [String] = []
    var generator = SystemRandomNumberGenerator()
    for _ in 0..<2000 {
        let index = Int.random(in: 0...keys.count, using: &generator)
        let key = SortKey.between(index > 0 ? keys[index - 1] : nil, index < keys.count ? keys[index] : nil)
        keys.insert(key, at: index)
    }
    #expect(keys == keys.sorted())
    #expect(Set(keys).count == keys.count)
    #expect(keys.allSatisfy { !$0.hasSuffix("0") })
}

@Test func repeatedFrontInsertsStayShort() {
    var first = SortKey.between(nil, nil)
    for _ in 0..<200 { first = SortKey.between(nil, first) }
    #expect(first.count < 60)
}

@Test func sortKeySequenceIsIncreasing() {
    let keys = SortKey.sequence(50, after: "V")
    #expect(keys == keys.sorted())
    #expect(keys.first! > "V")
}

// MARK: Migrations and seeding

@MainActor
@Test func migratesFromEmptyAndSeedsHome() async throws {
    let store = try BrowserStore.inMemory()
    let tables = try await store.read { db in
        try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
    }
    for table in ["profiles", "spaces", "sidebar_items", "favorites", "history", "history_fts", "archive",
                  "routing_rules", "settings", "window_state", ] {
        #expect(tables.contains(table), "missing \(table)")
    }
    #expect(BrowserCore.schemaVersion == 1)
    let applied = try await store.read { db in try Schema.migrator.appliedMigrations(db) }
    #expect(applied == Schema.migrationNames)

    let profiles = try await store.profiles()
    let spaces = try await store.spaces()
    #expect(profiles.map(\.name) == ["Default"])
    #expect(spaces.map(\.name) == ["Home"])
    #expect(spaces.first?.profileID == profiles.first?.id)
}

@MainActor
@Test func reopeningAFileKeepsDataAndDoesNotReseed() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("bc-\(UUID().uuidString)/keystone.sqlite")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    do {
        let store = try BrowserStore.open(at: url)
        let home = try #require(try await store.spaces().first)
        try await store.createTab(in: home.id, url: "https://a.example", title: "A")
    }
    let reopened = try BrowserStore.open(at: url)
    let spaces = try await reopened.spaces()
    #expect(spaces.count == 1)
    #expect(try await reopened.items(in: spaces[0].id).map(\.title) == ["A"])
}

// MARK: Spaces and profiles

@MainActor
@Test func spacesCanBeCreatedMovedRenamedAndDeleted() async throws {
    let store = try BrowserStore.inMemory()
    let home = try #require(try await store.spaces().first)
    let work = try await store.createSpace(name: "Work", icon: "briefcase")
    let play = try await store.createSpace(name: "Play", placement: .before(work.id))
    #expect(try await store.spaces().map(\.name) == ["Home", "Play", "Work"])

    try await store.moveSpace(home.id, to: .bottom)
    #expect(try await store.spaces().map(\.name) == ["Play", "Work", "Home"])

    try await store.renameSpace(play.id, to: "Fun")
    try await store.updateSpace(work.id) {
        $0.archiveAfterHours = 24
        $0.theme = try? JSONText(["hue": 210])
    }
    let updated = try #require(try await store.space(work.id))
    #expect(updated.archiveAfterHours == 24)
    #expect(try updated.theme?.decode([String: Int].self) == ["hue": 210])

    try await store.deleteSpace(play.id)
    try await store.deleteSpace(work.id)
    await #expect(throws: BrowserStoreError.lastSpace) { try await store.deleteSpace(home.id) }
}

@MainActor
@Test func profilesAreSeparateAndProtectedWhileInUse() async throws {
    let store = try BrowserStore.inMemory()
    let work = try await store.createProfile(name: "Work")
    let space = try await store.createSpace(name: "Office", profileID: work.id)
    #expect(space.profileID == work.id)
    #expect(Set(try await store.profiles().map(\.storageDir)).count == 2)
    await #expect(throws: BrowserStoreError.self) { try await store.deleteProfile(work.id) }
    try await store.deleteSpace(space.id)
    try await store.renameProfile(work.id, to: "Job")
    try await store.deleteProfile(work.id)
    #expect(try await store.profiles().map(\.name) == ["Default"])
}

// MARK: Sidebar

@MainActor
private func home(_ store: BrowserStore) async throws -> Space {
    try #require(try await store.spaces().first)
}

@MainActor
@Test func newTabsGoToTheTopOfToday() async throws {
    let store = try BrowserStore.inMemory()
    let space = try await home(store)
    let first = try await store.createTab(in: space.id, url: "https://1.example")
    try await store.createTab(in: space.id, url: "https://2.example")
    try await store.createTab(in: space.id, url: "https://3.example", placement: .after(first.id))
    let today = try await store.contents(of: space.id).today.map { $0.item.currentURL }
    #expect(today == ["https://2.example", "https://1.example", "https://3.example"])
}

@MainActor
@Test func moveRewritesOnlyTheMovedRow() async throws {
    let store = try BrowserStore.inMemory()
    let space = try await home(store)
    var tabs: [SidebarItem] = []
    for index in 0..<5 {
        tabs.append(try await store.createTab(in: space.id, url: "https://\(index).example", placement: .bottom))
    }
    let before = Dictionary(uniqueKeysWithValues: try await store.items(in: space.id).map { ($0.id, $0.sortKey) })
    try await store.moveItem(tabs[4].id, to: space.id, section: .today, placement: .after(tabs[0].id))
    let after = try await store.items(in: space.id)
    let changed = after.filter { before[$0.id] != $0.sortKey }
    #expect(changed.map(\.id) == [tabs[4].id])
    #expect(try await store.contents(of: space.id).today.map(\.id) == [tabs[0], tabs[4], tabs[1], tabs[2], tabs[3]].map(\.id))
}

@MainActor
@Test func foldersNestAndMoveWithTheirContents() async throws {
    let store = try BrowserStore.inMemory()
    let space = try await home(store)
    let other = try await store.createSpace(name: "Other")
    let folder = try await store.createFolder(in: space.id, title: "Reading")
    let inner = try await store.createFolder(in: space.id, title: "Later", parent: folder.id)
    let tab = try await store.createTab(in: space.id, url: "https://doc.example", section: .pinned, parent: inner.id)

    let tree = try await store.contents(of: space.id)
    #expect(tree.pinned.first?.children.first?.children.first?.id == tab.id)

    await #expect(throws: BrowserStoreError.self) {
        try await store.moveItem(folder.id, to: space.id, section: .pinned, parent: inner.id, placement: .top)
    }
    await #expect(throws: BrowserStoreError.self) {
        try await store.moveItem(tab.id, to: space.id, section: .pinned, parent: tab.id, placement: .top)
    }

    try await store.moveItem(folder.id, to: other.id, section: .today, placement: .top)
    let moved = try #require(try await store.item(tab.id))
    #expect(moved.spaceID == other.id && moved.section == .today && moved.parentID == inner.id)
    #expect(try await store.items(in: space.id).isEmpty)
    #expect(try await store.contents(of: other.id).flattened.map(\.id) == [folder.id, inner.id, tab.id])

    try await store.deleteItem(folder.id)
    #expect(try await store.items(in: other.id).isEmpty)
}

@MainActor
@Test func pinAndUnpinTrackThePinnedURL() async throws {
    let store = try BrowserStore.inMemory()
    let space = try await home(store)
    let tab = try await store.createTab(in: space.id, url: "https://mail.example/inbox")
    try await store.pin(tab.id)
    var item = try #require(try await store.item(tab.id))
    #expect(item.section == .pinned && item.pinnedURL == "https://mail.example/inbox")

    try await store.unpin(tab.id)
    item = try #require(try await store.item(tab.id))
    #expect(item.section == .today && item.pinnedURL == nil)
}

@MainActor
@Test func renameAndPayloadAndDisplayTitle() async throws {
    let store = try BrowserStore.inMemory()
    let space = try await home(store)
    let tab = try await store.createTab(in: space.id, url: "https://x.example", title: "Page")
    try await store.rename(tab.id, to: "Mine")
    #expect(try await store.item(tab.id)?.displayTitle == "Mine")
    try await store.rename(tab.id, to: "")
    #expect(try await store.item(tab.id)?.displayTitle == "Page")

    let note = try await store.insertItem(SidebarItem(spaceID: space.id, kind: .note, section: .pinned, sortKey: ""),
                                          placement: .top)
    try await store.setPayload(note.id, try JSONText(["text": "hello"]))
    #expect(try await store.item(note.id)?.payload?.decode([String: String].self) == ["text": "hello"])
    #expect(SidebarItem(spaceID: space.id, kind: .tab, section: .today, currentURL: "u", sortKey: "V").displayTitle == "u")
}

@MainActor
@Test func batchedUpdatesAreWrittenWithinTheInterval() async throws {
    let store = try BrowserStore.inMemory()
    store.flushInterval = .milliseconds(50)
    let space = try await home(store)
    let tab = try await store.createTab(in: space.id, url: "https://a.example")
    let activeAt = Date(timeIntervalSince1970: 1_000_000)
    for index in 0..<100 { store.updateTab(tab.id, title: "Title \(index)") }
    store.updateTab(tab.id, url: "https://b.example", faviconURL: "https://b.example/icon.png")
    store.markActive(tab.id, at: activeAt)
    #expect(store.pendingUpdateCount == 1)
    #expect(try await store.item(tab.id)?.title == "")

    try await Task.sleep(for: .milliseconds(400))
    let item = try #require(try await store.item(tab.id))
    #expect(item.title == "Title 99")
    #expect(item.currentURL == "https://b.example")
    #expect(item.faviconURL == "https://b.example/icon.png")
    #expect(item.lastActiveAt == activeAt)
    #expect(store.pendingUpdateCount == 0)
}

@MainActor
@Test func flushWritesImmediately() async throws {
    let store = try BrowserStore.inMemory()
    store.flushInterval = .seconds(60)
    let space = try await home(store)
    let tab = try await store.createTab(in: space.id, url: "https://a.example")
    store.updateTab(tab.id, title: "Now")
    await store.flush()
    #expect(try await store.item(tab.id)?.title == "Now")
}

@MainActor
@Test func observationYieldsCurrentValueThenChanges() async throws {
    let store = try BrowserStore.inMemory()
    let space = try await home(store)
    var iterator = store.observeContents(of: space.id).makeAsyncIterator()
    #expect(try await iterator.next()?.today.isEmpty == true)
    try await store.createTab(in: space.id, url: "https://seen.example")
    var latest = try await iterator.next()
    while latest?.today.isEmpty == true { latest = try await iterator.next() }
    #expect(latest?.today.first?.item.currentURL == "https://seen.example")

    var spaces = store.observeSpaces().makeAsyncIterator()
    #expect(try await spaces.next()?.count == 1)
    _ = try await store.createSpace(name: "Second")
    var names = try await spaces.next()?.map(\.name)
    while names?.count == 1 { names = try await spaces.next()?.map(\.name) }
    #expect(names == ["Home", "Second"])
}

// MARK: Archive

@MainActor
@Test func archiveAndRestore() async throws {
    let store = try BrowserStore.inMemory()
    let space = try await home(store)
    let tab = try await store.createTab(in: space.id, url: "https://a.example", title: "A")
    store.updateTab(tab.id, faviconURL: "https://a.example/f.ico")
    await store.flush()
    let entries = try await store.archive(tab.id, reason: .closed)
    #expect(entries.map(\.url) == ["https://a.example"])
    #expect(try await store.items(in: space.id).isEmpty)
    #expect(try await store.archiveEntries(in: space.id).first?.reason == .closed)

    let restored = try await store.restore(entries[0].id)
    #expect(restored.currentURL == "https://a.example" && restored.title == "A" && restored.section == .today)
    #expect(restored.faviconURL == "https://a.example/f.ico")
    #expect(try await store.archiveEntries().isEmpty)
}

@MainActor
@Test func archivingAFolderArchivesItsTabs() async throws {
    let store = try BrowserStore.inMemory()
    let space = try await home(store)
    let folder = try await store.createFolder(in: space.id, title: "F")
    try await store.createTab(in: space.id, url: "https://1.example", section: .pinned, parent: folder.id)
    try await store.createTab(in: space.id, url: "https://2.example", section: .pinned, parent: folder.id)
    let entries = try await store.archive(folder.id, reason: .manual)
    #expect(Set(entries.map(\.url)) == ["https://1.example", "https://2.example"])
    #expect(try await store.items(in: space.id).isEmpty)
}

@MainActor
@Test func staleTodayTabsAreAutoArchived() async throws {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let store = try BrowserStore.inMemory(now: { start })
    let space = try await home(store)  // archiveAfterHours defaults to 24
    #expect(space.archiveAfterHours == 24)
    let old = try await store.createTab(in: space.id, url: "https://old.example")
    let fresh = try await store.createTab(in: space.id, url: "https://fresh.example")
    let kept = try await store.createTab(in: space.id, url: "https://playing.example")
    let pinned = try await store.createTab(in: space.id, url: "https://pinned.example", section: .pinned)
    store.markActive(fresh.id, at: start.addingTimeInterval(23 * 3600))

    let later = start.addingTimeInterval(25 * 3600)
    #expect(Set(try await store.staleTabs(at: later).map(\.id)) == [old.id, fresh.id, kept.id])
    let archived = try await store.archiveStaleTabs(at: later, keeping: [kept.id])
    #expect(archived.map(\.url) == ["https://old.example"])
    #expect(archived.first?.reason == .auto)
    #expect(Set(try await store.items(in: space.id).map(\.id)) == [fresh.id, kept.id, pinned.id])

    try await store.updateSpace(space.id) { $0.archiveAfterHours = nil }
    #expect(try await store.staleTabs(at: later.addingTimeInterval(1e6)).isEmpty)
}

@MainActor
@Test func archivePurgeAndDelete() async throws {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let store = try BrowserStore.inMemory(now: { start })
    let space = try await home(store)
    let tab1 = try await store.createTab(in: space.id, url: "https://1.example")
    let tab2 = try await store.createTab(in: space.id, url: "https://2.example")
    let first = try await store.archive(tab1.id, reason: .manual)
    try await store.archive(tab2.id, reason: .manual)
    try await store.deleteArchiveEntry(first[0].id)
    #expect(try await store.archiveEntries().count == 1)
    #expect(try await store.purgeArchive(olderThan: start.addingTimeInterval(1)) == 1)
    var observed = store.observeArchive().makeAsyncIterator()
    #expect(try await observed.next()?.isEmpty == true)
}

// MARK: Favorites, routing, settings, window state

@MainActor
@Test func favoritesKeepTheirOrder() async throws {
    let store = try BrowserStore.inMemory()
    let mail = try await store.addFavorite(url: "https://mail.example", title: "Mail")
    let docs = try await store.addFavorite(url: "https://docs.example", title: "Docs")
    let chat = try await store.addFavorite(url: "https://chat.example", title: "Chat", placement: .top)
    #expect(try await store.favorites().map(\.title) == ["Chat", "Mail", "Docs"])
    try await store.moveFavorite(chat.id, to: .after(docs.id))
    try await store.updateFavorite(mail.id, title: "Inbox", faviconURL: "https://mail.example/i.png")
    try await store.removeFavorite(docs.id)
    let favorites = try await store.favorites()
    #expect(favorites.map(\.title) == ["Inbox", "Chat"])
    #expect(favorites.first?.faviconURL == "https://mail.example/i.png")
    var stream = store.observeFavorites().makeAsyncIterator()
    #expect(try await stream.next()?.count == 2)
}

@MainActor
@Test func routingRulesStoreOpaquePayloads() async throws {
    let store = try BrowserStore.inMemory()
    let first = try await store.addRoutingRule(try JSONText(["host": "a"]))
    let second = try await store.addRoutingRule(try JSONText(["host": "b"]))
    try await store.moveRoutingRule(second.id, to: .top)
    try await store.updateRoutingRule(first.id, payload: try JSONText(["host": "c"]))
    let rules = try await store.routingRules()
    #expect(try rules.map { try $0.payload.decode([String: String].self)["host"] } == ["b", "c"])
    try await store.deleteRoutingRule(second.id)
    #expect(try await store.routingRules().count == 1)
    await #expect(throws: BrowserStoreError.self) {
        try await store.updateRoutingRule(second.id, payload: JSONText(rawValue: "{}"))
    }
}

@MainActor
@Test func settingsRoundTripAnyCodable() async throws {
    struct Search: Codable, Equatable, Sendable { var engine: String; var suggest: Bool }
    let store = try BrowserStore.inMemory()
    #expect(try await store.setting("search", as: Search.self) == nil)
    try await store.setSetting("search", to: Search(engine: "ddg", suggest: true))
    try await store.setSetting("search", to: Search(engine: "kagi", suggest: false))
    #expect(try await store.setting("search", as: Search.self) == Search(engine: "kagi", suggest: false))
    try await store.removeSetting("search")
    #expect(try await store.rawSetting("search") == nil)
}

@MainActor
@Test func windowStateRoundTrips() async throws {
    let store = try BrowserStore.inMemory()
    #expect(try await store.windowState() == WindowState())
    let space = try await home(store)
    let tab = try await store.createTab(in: space.id, url: "https://a.example")
    let state = WindowState(frame: .init(x: 10, y: 20, width: 1200, height: 800), sidebarWidth: 280,
                            activeSpaceID: space.id, activeItemBySpace: [space.id: tab.id])
    try await store.saveWindowState(state)
    try await store.saveWindowState(state)
    #expect(try await store.windowState() == state)
}

@Test func jsonTextIsStable() throws {
    let first = try JSONText(["b": 1, "a": 2])
    let second = try JSONText(["a": 2, "b": 1])
    #expect(first == second)
    #expect(first.rawValue == #"{"a":2,"b":1}"#)
}
