@testable import AppShell
import BrowserCore
import EngineKit
import Foundation
import Testing

private let mailURL = "https://mail.example/"
private let inboxURL = URL(string: "https://mail.example/inbox")!
private let tabURL = URL(string: "https://mail.example/other")!

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

/// Held by the manager's clock closure: its background tasks can outlive a test.
@MainActor
private final class Clock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
private struct Harness {
    let store: BrowserStore
    let engine = FakeEngine()
    let clock = Clock()
    let tabs: TabManager

    init(store: BrowserStore? = nil) async throws {
        self.store = try store ?? BrowserStore.inMemory()
        tabs = TabManager(store: self.store, engine: engine, engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-favorites"),
                          now: { [clock] in clock.now })
        await tabs.start()
    }

    func addFavorite() async throws -> Favorite {
        let favorite = try await store.addFavorite(url: mailURL, title: "Mail")
        await waitFor { tabs.knownFavorites.contains(favorite.id) }
        return favorite
    }

    func fake(_ id: SidebarItemID) -> FakeTab? { tabs.liveTab(for: id) as? FakeTab }
}

@MainActor
@Test func aFavoriteOpensItsOwnPageOutsideTheTabList() async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    let favorite = try await harness.addFavorite()
    let sameSite = try #require(await tabs.openTab(tabURL))
    let space = try #require(tabs.activeSpaceID)

    let session = try #require(await tabs.openFavorite(favorite))
    #expect(tabs.activeItemID == session)
    #expect(session != sameSite)
    #expect(tabs.activeTab?.state.url?.absoluteString == mailURL)
    #expect(try await harness.store.contents(of: space).flattened.map(\.id) == [sameSite])

    // Going away and back keeps the page, wherever it navigated to.
    let page = try #require(harness.fake(session))
    page.load(inboxURL)
    await tabs.activate(sameSite)
    #expect(page.isHidden)
    await tabs.openFavorite(favorite)
    #expect(harness.fake(session) === page)
    #expect(page.state.url == inboxURL)

    // Archiving stale tabs leaves it alone although it has no row.
    await tabs.archiveStaleTabs()
    #expect(harness.fake(session) === page)
    tabs.stop()
}

@MainActor
@Test func anIdleFavoriteUnloadsAndComesBackWhereItWas() async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    let favorite = try await harness.addFavorite()
    let session = try #require(await tabs.openFavorite(favorite))
    let page = try #require(harness.fake(session))
    page.load(inboxURL)
    await tabs.openTab(tabURL)
    harness.clock.now += Double(tabs.idleUnloadMinutes + 1) * 60
    #expect(tabs.unloadIdleTabs() == [session])
    #expect(page.state.isUnloaded)

    await tabs.openFavorite(favorite)
    #expect(harness.fake(session) === page)
    #expect(!page.state.isUnloaded)
    #expect(page.state.url == inboxURL)
    tabs.stop()
}

@MainActor
@Test func closingAFavoriteShowsTheLastUsedTabAndStartsOver() async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    let favorite = try await harness.addFavorite()
    let older = try #require(await tabs.openTab(tabURL))
    harness.clock.now += 1
    let newer = try #require(await tabs.openTab(tabURL))
    await waitFor { tabs.contents.flattened.count == 2 }
    harness.clock.now += 1
    await tabs.activate(older)
    harness.clock.now += 1
    let session = try #require(await tabs.openFavorite(favorite))
    harness.fake(session)?.load(inboxURL)

    await tabs.closeActive()
    #expect(tabs.activeItemID == older, "not \(newer), the first in the list")
    #expect(tabs.liveTab(for: session) == nil)
    #expect(try await harness.store.archiveEntries().isEmpty)

    await tabs.openFavorite(favorite)
    #expect(tabs.activeTab?.state.url?.absoluteString == mailURL)
    tabs.stop()
}

@MainActor
@Test func removingAFavoriteClosesItsPage() async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    let favorite = try await harness.addFavorite()
    let tab = try #require(await tabs.openTab(tabURL))
    await waitFor { tabs.contents.flattened.count == 1 }
    let session = try #require(await tabs.openFavorite(favorite))

    try await harness.store.removeFavorite(favorite.id)
    await waitFor { !tabs.isFavoriteSession(session) }
    #expect(!tabs.isFavoriteSession(session))
    #expect(tabs.activeItemID == tab)
    #expect(tabs.liveTab(for: session) == nil)
    #expect(tabs.item(session) == nil)
    tabs.stop()
}

@MainActor
@Test func spacesShareAFavoritesPageOnlyWithinAProfile() async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    let home = try #require(tabs.activeSpaceID)
    let favorite = try await harness.addFavorite()
    let reading = try await harness.store.createSpace(name: "Reading")
    let profile = try await harness.store.createProfile(name: "Work")
    let work = try await harness.store.createSpace(name: "Work", profileID: profile.id)
    await waitFor { tabs.spaces.count == 3 && tabs.profileList.count == 2 }
    let session = try #require(await tabs.openFavorite(favorite))
    let page = try #require(harness.fake(session))

    await tabs.switchToSpace(reading.id)
    #expect(await tabs.openFavorite(favorite) == session)
    #expect(tabs.activeSpaceID == reading.id)
    #expect(harness.fake(session) === page)

    await tabs.switchToSpace(work.id)
    let workSession = try #require(await tabs.openFavorite(favorite))
    #expect(workSession != session)
    #expect(tabs.activeSpaceID == work.id)
    #expect(tabs.activeTab?.profile !== page.profile)

    // Home remembers the session that Reading showed last; it comes along.
    await tabs.switchToSpace(home)
    #expect(tabs.activeSpaceID == home)
    #expect(tabs.activeItemID == session)

    // Reading now uses another profile: its remembered session must not pull the user back to Home.
    try await harness.store.updateSpace(reading.id) { $0.profileID = profile.id }
    await waitFor { tabs.profileID(of: reading.id) == profile.id }
    await tabs.switchToSpace(reading.id)
    #expect(tabs.activeSpaceID == reading.id)
    #expect(tabs.activeItemID == nil)

    // Deleting a space ends the sessions showing in it.
    try await tabs.deleteSpace(work.id, archivingInto: home)
    #expect(!tabs.isFavoriteSession(workSession))
    #expect(tabs.liveTab(for: workSession) == nil)
    tabs.stop()
}

@MainActor
@Test func aSelectedFavoriteReturnsAfterARelaunch() async throws {
    let harness = try await Harness()
    let favorite = try await harness.addFavorite()
    let space = try #require(harness.tabs.activeSpaceID)
    let session = try #require(await harness.tabs.openFavorite(favorite))
    await harness.tabs.saveNow()
    harness.tabs.stop()

    let relaunched = try await Harness(store: harness.store)
    #expect(relaunched.tabs.activeItemID == session)
    #expect(relaunched.tabs.activeTab?.state.url?.absoluteString == mailURL)
    #expect(try await harness.store.contents(of: space).flattened.isEmpty)
    relaunched.tabs.stop()

    // Removed while the app was closed: nothing to restore.
    try await harness.store.removeFavorite(favorite.id)
    let without = try await Harness(store: harness.store)
    #expect(without.tabs.activeItemID == nil)
    without.tabs.stop()
}

@MainActor
@Test func aPageThatClosesItselfLeavesNoStateBehind() async throws {
    let harness = try await Harness()
    let tabs = harness.tabs
    let favorite = try await harness.addFavorite()
    let session = try #require(await tabs.openFavorite(favorite))
    let page = try #require(harness.fake(session))
    await waitFor { tabs.tabStates[session]?.url?.absoluteString == mailURL }
    // Let the state observer start waiting, so the next update is still undelivered at the close.
    try await Task.sleep(for: .milliseconds(20))

    page.load(inboxURL)
    page.close()
    #expect(tabs.tabStates[session] == nil)
    try await Task.sleep(for: .milliseconds(50))
    #expect(tabs.tabStates[session] == nil, "a late update must not bring the closed page back")
    #expect(tabs.activeTab == nil)

    await tabs.openFavorite(favorite)
    #expect(tabs.activeTab?.state.url?.absoluteString == mailURL)
    tabs.stop()
}
