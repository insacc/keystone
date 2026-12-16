import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Sidebar
import Testing

@MainActor
private struct FavoriteHarness {
    let store: BrowserStore
    let shell: Shell
    let actions: SidebarActions
    var tabs: TabManager { shell.tabManager }

    init() async throws {
        store = try BrowserStore.inMemory()
        shell = Shell(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-favorites"))
        actions = SidebarActions(tabs: shell.tabManager)
        await shell.tabManager.start()
    }

    func addFavorite(_ address: String, title: String = "Custom") async throws -> Favorite {
        try await store.addFavorite(url: address, title: title, faviconURL: "https://old.test/icon.png")
    }

    /// The favorite as saved now.
    func saved(_ favorite: Favorite) async throws -> Favorite {
        try #require(try await store.favorites().first { $0.id == favorite.id })
    }

    func open(_ address: String) async throws -> (id: SidebarItemID, tab: FakeTab) {
        let url = try #require(URL(string: address))
        let id = try #require(await tabs.openTab(url))
        return (id, try #require(tabs.liveTab(for: id) as? FakeTab))
    }

    /// Tab states and contents arrive through observation.
    func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

@MainActor
@Test func replacingWithAPageOnTheSameSiteKeepsTitleAndIcon() async throws {
    let harness = try await FavoriteHarness()
    let favorite = try await harness.addFavorite("https://a.test")
    #expect(!harness.actions.canReplaceURL(of: favorite), "no page is open")

    let (_, tab) = try await harness.open("https://a.test/")
    #expect(!harness.actions.canReplaceURL(of: favorite), "only a trailing slash differs")

    tab.load(try #require(URL(string: "https://a.test/inbox")))
    await harness.waitUntil { harness.actions.canReplaceURL(of: favorite) }
    #expect(harness.actions.canReplaceURL(of: favorite), "updates on navigation, without switching tabs")

    await harness.actions.replaceURLWithCurrentPage(favorite)
    let saved = try await harness.saved(favorite)
    #expect(saved.url == "https://a.test/inbox")
    #expect(saved.title == "Custom")
    #expect(saved.faviconURL == "https://old.test/icon.png")
    #expect(!harness.actions.canReplaceURL(of: saved))
    harness.tabs.stop()
}

@MainActor
@Test func replacingWithAnotherSiteTakesItsTitleAndIcon() async throws {
    let harness = try await FavoriteHarness()
    let favorite = try await harness.addFavorite("https://old.test/")
    let (id, tab) = try await harness.open("https://new.test/page")
    tab.finishLoading(title: "New Page")
    await harness.waitUntil { harness.tabs.tabStates[id]?.title == "New Page" }

    await harness.actions.replaceURLWithCurrentPage(favorite)
    let saved = try await harness.saved(favorite)
    #expect(saved.url == "https://new.test/page")
    #expect(saved.title == "New Page")
    #expect(saved.faviconURL == "https://new.test/favicon.ico", "the old site's icon doesn't remain")
    harness.tabs.stop()
}

@MainActor
@Test func nonWebPagesCannotReplaceAFavorite() async throws {
    let harness = try await FavoriteHarness()
    let favorite = try await harness.addFavorite("https://a.test/")
    _ = try await harness.open("about:blank")
    #expect(!harness.actions.canReplaceURL(of: favorite))
    await harness.actions.replaceURLWithCurrentPage(favorite)
    #expect(try await harness.saved(favorite).url == "https://a.test/")
    harness.tabs.stop()
}

@MainActor
@Test func editingAFavoriteURLAcceptsOnlyWebAddresses() async throws {
    let harness = try await FavoriteHarness()
    let favorite = try await harness.addFavorite("https://a.test/")
    for input in ["", "   ", "not an address", "javascript:alert(1)", "https://"] {
        await harness.actions.editURL(of: favorite, to: input)
        #expect(try await harness.saved(favorite).url == "https://a.test/", "ignores \(input)")
    }
    await harness.actions.editURL(of: favorite, to: " a.test/settings ")
    var saved = try await harness.saved(favorite)
    #expect(saved.url == "https://a.test/settings")
    #expect(saved.faviconURL == "https://old.test/icon.png")

    await harness.actions.editURL(of: saved, to: "b.test")
    saved = try await harness.saved(favorite)
    #expect(saved.url == "https://b.test")
    #expect(saved.title == "Custom")
    #expect(saved.faviconURL == "https://b.test/favicon.ico")
    harness.tabs.stop()
}

@MainActor
@Test func resettingReturnsTheLoadedTabToTheSavedURL() async throws {
    let harness = try await FavoriteHarness()
    let favorite = try await harness.addFavorite("https://a.test/")
    #expect(!harness.actions.canResetURL(of: favorite), "nothing is loaded")
    let (id, tab) = try await harness.open("https://a.test/deep")
    _ = try await harness.open("https://other.test/")
    await harness.waitUntil { harness.actions.canResetURL(of: favorite) }
    #expect(harness.actions.canResetURL(of: favorite))

    await harness.actions.resetToFavoriteURL(favorite)
    #expect(tab.state.url?.absoluteString == "https://a.test/")
    #expect(harness.tabs.activeItemID == id)
    await harness.waitUntil { !harness.actions.canResetURL(of: favorite) }
    #expect(!harness.actions.canResetURL(of: favorite))
    harness.tabs.stop()
}

@MainActor
@Test func theLoadedTabPrefersTheActiveOneAndClosingKeepsTheFavorite() async throws {
    let harness = try await FavoriteHarness()
    let favorite = try await harness.addFavorite("https://a.test/")
    #expect(harness.actions.loadedTab(for: favorite) == nil)
    let (first, _) = try await harness.open("https://a.test/1")
    let (second, _) = try await harness.open("https://a.test/2")
    #expect(harness.actions.loadedTab(for: favorite)?.id == second)
    await harness.tabs.activate(first)
    #expect(harness.actions.loadedTab(for: favorite)?.id == first)

    for _ in 0..<2 {
        await harness.waitUntil { harness.actions.loadedTab(for: favorite) != nil }
        await harness.actions.close(try #require(harness.actions.loadedTab(for: favorite)))
    }
    // Closing settles asynchronously; under load the last close can land after `close` returns.
    await harness.waitUntil { harness.actions.loadedTab(for: favorite) == nil }
    #expect(harness.actions.loadedTab(for: favorite) == nil)
    #expect(try await harness.store.favorites().map(\.id) == [favorite.id])
    harness.tabs.stop()
}

@MainActor
@Test func favoritesRenameDuplicateAndRemove() async throws {
    let harness = try await FavoriteHarness()
    let favorite = try await harness.addFavorite("https://a.test/")
    await harness.actions.renameFavorite(favorite, to: "  Mail ")
    #expect(try await harness.saved(favorite).title == "Mail")
    await harness.actions.renameFavorite(favorite, to: "  ")
    #expect(try await harness.saved(favorite).title == "Mail")

    let (open, _) = try await harness.open("https://a.test/")
    await harness.actions.duplicateFavorite(favorite)
    #expect(harness.tabs.activeItemID != open, "opens another tab though the site is already open")

    await harness.actions.removeFavorite(favorite)
    #expect(try await harness.store.favorites().isEmpty)
    await harness.actions.renameFavorite(favorite, to: "Gone")  // logged, not thrown
    #expect(try await harness.store.favorites().isEmpty)
    harness.tabs.stop()
}
