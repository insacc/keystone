import AppKit
import AppShell
import BrowserCore
@testable import Sidebar
import Testing

@MainActor
@Test func aFailedRefreshKeepsTheTabsAndShowsWhy() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1", "2")
    let entry = try await harness.entry(folder)
    let cell = ItemCellView()
    func show() async throws { cell.configure(item: try await harness.item(folder), state: nil, image: nil) }
    try await show()
    #expect(cell.toolTip?.hasPrefix("Updated ") == true)
    #expect(cell.icon.contentTintColor == .secondaryLabelColor)
    #expect(cell.accessibilityLabel() == "Live folder: Blog")

    harness.source.set { $0.isOffline = true }
    await harness.controller.refresh(folder)
    #expect(try await harness.paths(folder) == ["1", "2"])
    let status = "Couldn't refresh: Couldn't reach a.test."
    try await show()
    #expect(cell.toolTip == status)
    #expect(cell.icon.contentTintColor == .systemOrange)
    try await harness.settle { harness.menu(for: entry).first == status }

    harness.source.set { $0.isOffline = false }
    await harness.controller.refresh(folder)
    #expect(try await harness.live(folder).lastError == nil)
    try await show()
    #expect(cell.icon.contentTintColor == .secondaryLabelColor)

    // A reused cell keeps nothing of it.
    cell.configure(item: SidebarItem(spaceID: harness.space, kind: .folder, section: .pinned, title: "Plain", sortKey: "a"),
                   state: nil, image: nil)
    #expect(cell.toolTip == nil)
    #expect(cell.accessibilityLabel() == "Plain")
}

@Test func liveFolderIconsFollowTheSource() {
    var live = LiveFolderPayload(source: .feed(url: URL(string: "https://a.test")!))
    #expect(live.symbolName == "dot.radiowaves.up.forward")
    live.source = .gitHubPullRequests(owner: "o", repository: "r")
    #expect(live.symbolName == "arrow.triangle.pull")
    live.lastError = "x"
    #expect(live.symbolName == "exclamationmark.triangle")
    for name in ["dot.radiowaves.up.forward", "arrow.triangle.pull", "exclamationmark.triangle"] {
        #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil)
    }
}

@MainActor
@Test func liveFoldersRefuseDrops() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1", "2")
    let plain = try await harness.store.createFolder(in: harness.space, title: "Plain")
    let entry = try await harness.entry(folder)
    let plainEntry = try await harness.entry(plain.id)
    try await harness.settle { entry.children.count == 2 }
    let rows = harness.outline.rows
    for index in [-1, 0, 1, 2] {
        for dragged in [nil, plainEntry, entry.children[0]] {
            #expect(DropResolver.destination(rows: rows, parent: entry, index: index, dragged: dragged) == nil)
        }
        #expect(DropResolver.destination(rows: rows, parent: plainEntry, index: min(index, 0), dragged: nil) != nil)
    }
    #expect(DropResolver.destination(rows: rows, parent: plainEntry, index: -1, dragged: entry) != nil,
            "the folder itself can still move")
}

@MainActor
@Test func menusOfferLiveFolderActions() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    let folder = try await harness.create("1")
    let plain = try await harness.store.createFolder(in: harness.space, title: "Plain")
    let entry = try await harness.entry(folder)
    try await harness.settle { entry.children.count == 1 }
    let liveMenu = harness.menu(for: entry)
    #expect(liveMenu.first?.hasPrefix("Updated ") == true)
    #expect(Array(liveMenu.dropFirst()) == ["Refresh", "Rename", "-", "Delete Folder"])
    #expect(harness.menu(for: try await harness.entry(plain.id)) == ["New Folder Inside", "Rename", "-", "Delete Folder"])
    #expect(harness.menu(for: entry.children[0]).suffix(3) == ["Remove from Folder", "-", "Close"])
    #expect(harness.menu(for: nil) == ["New Tab", "New Folder", "New Live Folder…"])

    let menu = NSMenu()
    harness.outline.menuBuilder.fill(menu, for: entry)
    menu.update()
    #expect(menu.items.first?.isEnabled == false, "the status line cannot be chosen")
}

@MainActor
@Test func theSheetCreatesAFolderOrSaysWhyNot() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    var closed = 0
    let model = LiveFolderSheetModel(controller: harness.controller, space: harness.space) { closed += 1 }
    #expect(!model.canCreate)
    model.input = "  "
    #expect(!model.canCreate)

    model.input = "ftp://example.com/feed"
    await model.create()
    #expect(model.errorMessage == "Enter a feed address that starts with https://.")
    model.input = "ftp://example.com/feed"
    #expect(model.errorMessage != nil, "writing the same text back is not an edit")
    model.kind = .gitHubPullRequests
    #expect(model.errorMessage == nil)
    model.input = "not a repo"
    await model.create()
    #expect(model.errorMessage == "Enter a repository as owner/name or its github.com address.")
    #expect(harness.source.requests == 0)

    model.kind = .feed
    model.input = "a.test/feed"
    harness.source.set { $0.isOffline = true }
    await model.create()
    #expect(model.errorMessage == "Couldn't reach a.test.")
    #expect(closed == 0 && !model.isCreating)
    #expect(try await harness.store.items(in: harness.space).isEmpty)

    model.input += "/"
    #expect(model.errorMessage == nil)
    harness.source.set { $0.isOffline = false }
    await model.create()
    #expect(closed == 1)
    #expect(try await harness.store.items(in: harness.space).map(\.title) == ["Blog"])
}

@MainActor
@Test func cancellingTheSheetWhileItLoadsCreatesNothing() async throws {
    let harness = try await LiveHarness()
    defer { harness.stop() }
    var closed = 0
    let model = LiveFolderSheetModel(controller: harness.controller, space: harness.space) { closed += 1 }
    harness.source.set { $0.isPaused = true }
    model.input = "a.test/feed"
    model.submit()
    try await harness.settle { harness.source.requests == 1 }
    #expect(model.isCreating && !model.canCreate)
    model.cancel()
    harness.source.set { $0.isPaused = false }
    try await harness.settle { !model.isCreating }
    #expect(closed == 1)
    #expect(try await harness.store.items(in: harness.space).isEmpty)
}

@MainActor
@Test func theCommandIsRegisteredWithoutAShortcut() throws {
    let registry = FeatureRegistry()
    registry.install(SidebarFeature())
    let command = try #require(registry.commands.command("sidebar.newLiveFolder"))
    #expect(command.title == "New Live Folder…" && command.shortcut == nil)
}
