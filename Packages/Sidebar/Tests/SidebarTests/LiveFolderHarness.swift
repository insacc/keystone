import AppKit
import AppShell
import BrowserCore
import EngineKit
import os
@testable import Sidebar
import Testing

/// A source whose answers the test sets, and the clock the controller reads.
final class FakeSource: Sendable {
    struct State: Sendable {
        var title = "Blog"
        var entries: [(path: String, title: String)] = []
        var isOffline = false
        var isPaused = false
        var requests = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ change: (inout State) -> Void) { state.withLockUnchecked { change(&$0) } }
    var requests: Int { state.withLock { $0.requests } }

    func list(_ names: String...) { set { $0.entries = names.map { ($0, "Post \($0)") } } }

    var fetcher: LiveFolderFetcher {
        LiveFolderFetcher { [self] request in
            set { $0.requests += 1 }
            while state.withLock({ $0.isPaused }) { try await Task.sleep(for: .milliseconds(5)) }
            let current = state.withLock { $0 }
            if current.isOffline { throw URLError(.notConnectedToInternet) }
            let items = current.entries.map { "<item><title>\($0.title)</title><link>https://a.test/\($0.path)</link></item>" }
            let body = "<rss><channel><title>\(current.title)</title>\(items.joined())</channel></rss>"
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
}

/// A real sidebar over an in-memory store, with a live folder controller on a fake source.
@MainActor
final class LiveHarness {
    static let feed = LiveFolderSource.feed(url: URL(string: "https://a.test/feed")!)
    let shell: Shell
    let source = FakeSource()
    let controller: LiveFolderController
    let container: SidebarContainerView
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    var store: BrowserStore { shell.store }
    var tabs: TabManager { shell.tabManager }
    var outline: SidebarOutline { container.outline }
    var space: SpaceID { tabs.activeSpaceID! }

    init() async throws {
        shell = Shell(store: try .inMemory(), engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-live-folder"))
        await shell.tabManager.start()
        var readClock: () -> Date = Date.init
        controller = LiveFolderController(tabs: shell.tabManager, fetcher: source.fetcher, now: { readClock() })
        container = SidebarContainerView(shell: shell, liveFolders: controller)
        readClock = { [unowned self] in clock }
    }

    func create(_ names: String...) async throws -> SidebarItemID {
        source.set { $0.entries = names.map { ($0, "Post \($0)") } }
        return try await controller.create(Self.feed, in: space)
    }

    func item(_ id: SidebarItemID) async throws -> SidebarItem { try #require(try await store.item(id)) }

    func live(_ id: SidebarItemID) async throws -> LiveFolderPayload {
        try #require(FolderPayload.decode(try await item(id)).live)
    }

    func children(_ folder: SidebarItemID) async throws -> [SidebarItem] {
        try await store.items(in: space).filter { $0.parentID == folder }.sorted { $0.sortKey < $1.sortKey }
    }

    /// The entries in the folder, by the last part of their pinned link.
    func paths(_ folder: SidebarItemID) async throws -> [String] {
        try await children(folder).map { $0.pinnedURL.map { String($0.dropFirst("https://a.test/".count)) } ?? "-" }
    }

    func child(_ path: String, _ folder: SidebarItemID) async throws -> SidebarItem {
        try #require(try await children(folder).first { $0.pinnedURL == "https://a.test/\(path)" })
    }

    func settle(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    func entry(_ id: SidebarItemID) async throws -> SidebarEntry {
        try await settle { outline.rows.entry(for: id) != nil }
        return try #require(outline.rows.entry(for: id))
    }

    func menu(for entry: SidebarEntry?) -> [String] {
        let menu = NSMenu()
        outline.menuBuilder.fill(menu, for: entry)
        return menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
    }

    func stop() {
        container.favorites.stop()
        controller.stop()
        tabs.stop()
    }
}
