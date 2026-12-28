import AppKit
import AppShell
import BrowserCore
import EngineKit
@testable import Essentials
import Foundation
import Testing

@MainActor
struct Harness {
    let store: BrowserStore
    let shell: Shell
    let essentials: Essentials
    var tabs: TabManager { shell.tabManager }

    init(store: BrowserStore? = nil) async throws {
        self.store = try store ?? BrowserStore.inMemory()
        shell = Shell(store: self.store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-ess"))
        essentials = Essentials(shell: shell)
        essentials.install()
        await shell.tabManager.start()
    }

    func open(_ url: String, activate: Bool = true) async throws -> (SidebarItemID, FakeTab) {
        let id = try #require(await tabs.openTab(URL(string: url)!, activate: activate))
        let tab = try #require(tabs.liveTab(for: id) as? FakeTab)
        return (id, tab)
    }
}

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(EssentialsFeature())
    #expect(registry.installedFeatureIDs == [EssentialsFeature.id])
}

@MainActor
@Test func addsDownloadsToTheLibrary() async throws {
    let harness = try await Harness()
    #expect(harness.shell.registry.library.sections.map(\.title) == ["Downloads"])
    harness.tabs.stop()
}

@MainActor
@Test func registersArcShortcutsWithoutConflicts() async throws {
    let harness = try await Harness()
    let commands = harness.shell.registry.commands
    let expected: [String: KeyboardShortcut] = [
        "find.show": KeyboardShortcut("f"),
        "zoom.in": KeyboardShortcut("="),
        "zoom.out": KeyboardShortcut("-"),
        "zoom.reset": KeyboardShortcut("0"),
        "page.print": KeyboardShortcut("p"),
        "tab.copyURL": KeyboardShortcut("c", modifiers: [.command, .shift]),
        "tab.togglePin": KeyboardShortcut("d"),
        "tab.select1": KeyboardShortcut("1"),
        "tab.select8": KeyboardShortcut("8"),
        "tab.selectLast": KeyboardShortcut("9"),
        "tab.nextRecent": KeyboardShortcut("\t", modifiers: [.control]),
        "tab.previousRecent": KeyboardShortcut("\t", modifiers: [.control, .shift]),
        "file.open": KeyboardShortcut("o"),
    ]
    for (id, shortcut) in expected {
        #expect(commands.command(id)?.shortcut == shortcut, "\(id)")
    }
    // AppShell's built-ins cover the rest of Arc's set.
    for id in ["tab.new", "address.focus", "tab.close", "sidebar.toggle", "page.devtools"] {
        #expect(commands.command(id)?.shortcut != nil, "\(id)")
    }
    #expect(harness.shell.registry.shortcuts.conflicts.isEmpty)
    let menu = harness.shell.registry.shortcuts.makeMainMenu()
    let titles = Set(menu.items.flatMap { $0.submenu?.items.map(\.title) ?? [] })
    for title in ["Find…", "Zoom In", "Print…", "Export as PDF…", "Pin / Unpin Tab", "Next Recent Tab"] {
        #expect(titles.contains(title), "\(title) is in the menu bar")
    }
    let sections = harness.shell.registry.settingsPanes.sections
    #expect(sections.contains { $0.id == "downloads" && $0.tab == .profiles })
    #expect(sections.contains { $0.id == "permissions" && $0.tab == .profiles })
    #expect(sections.contains { $0.id == "shortcuts" && $0.tab == .shortcuts })
    harness.tabs.stop()
}

@MainActor
@Test func shortcutSearchMatchesTitleOrShortcutInAnyCase() {
    let commands = [
        Command(id: "find", title: "Find…", shortcut: KeyboardShortcut("f")) {},
        Command(id: "copy", title: "Copy URL", shortcut: KeyboardShortcut("c", modifiers: [.command, .shift])) {},
        Command(id: "plain", title: "Find Nothing") {},
    ]
    #expect(ShortcutRow.rows(for: commands).map(\.id) == ["copy", "find"], "only commands with a shortcut, by title")
    #expect(ShortcutRow.rows(for: commands, matching: "FIND").map(\.id) == ["find"])
    #expect(ShortcutRow.rows(for: commands, matching: "⌘c").map(\.id) == ["copy"])
    #expect(ShortcutRow.rows(for: commands, matching: "zzz").isEmpty)
}

// MARK: Find

@MainActor
@Test func findCountsMatchesAndSteps() async throws {
    let harness = try await Harness()
    let (_, tab) = try await harness.open("https://a.example/")
    tab.content = "Keystone is a browser. A keystone holds an arch. KEYSTONE."
    let find = harness.essentials.find
    find.query = "keystone"
    await find.search(forward: true, restart: true)
    #expect(find.result.matchCount == 3)
    #expect(find.label == "1 of 3")
    find.matchCase = true
    await find.search(forward: true, restart: true)
    #expect(find.result.matchCount == 1)
    find.query = "absent"
    await find.search(forward: true, restart: true)
    #expect(find.label == "No matches")
    var closed = false
    find.onClose = { closed = true }
    find.close()
    #expect(closed)
    harness.tabs.stop()
}

// MARK: Zoom

@Test func zoomStepsFollowChrome() {
    #expect(ZoomController.step(from: 1, by: 1) == 1.1)
    #expect(ZoomController.step(from: 1, by: -1) == 0.9)
    #expect(ZoomController.step(from: 5, by: 1) == 5)
    #expect(ZoomController.step(from: 0.25, by: -1) == 0.25)
    #expect(ZoomController.step(from: 1.15, by: 1) == 1.25, "off-step factors snap to the next step")
    #expect(ZoomController.site(of: URL(string: "https://www.example.com/a")) == "example.com")
}

@MainActor
@Test func zoomIsRememberedPerSite() async throws {
    let harness = try await Harness()
    let (_, tab) = try await harness.open("https://news.example/")
    await harness.essentials.zoom.zoomIn()
    await harness.essentials.zoom.zoomIn()
    #expect(abs(tab.state.zoomFactor - 1.25) < 0.001)
    #expect(harness.essentials.toaster.lastText == "125%")
    let saved = try await harness.store.setting(ZoomController.settingKey, as: [String: Double].self)
    #expect(saved?["news.example"] == 1.25)

    // A new tab on the same site gets it, another site does not.
    let (_, same) = try await harness.open("https://news.example/page")
    let (_, other) = try await harness.open("https://other.example/")
    await harness.essentials.zoom.tabStatesChanged()
    #expect(abs(same.state.zoomFactor - 1.25) < 0.001)
    #expect(other.state.zoomFactor == 1)

    // Reset forgets the site.
    await harness.essentials.zoom.reset()
    #expect(other.state.zoomFactor == 1)
    harness.tabs.stop()
}

// MARK: Context menu

@MainActor
@Test func contextMenuIsBuiltFromParams() async throws {
    let harness = try await Harness()
    _ = try await harness.store.createSpace(name: "Work")
    for _ in 0..<50 where harness.tabs.spaces.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
    let (_, tab) = try await harness.open("https://a.example/")

    func titles(_ params: ContextMenuParams) throws -> [String] {
        let menu = try #require(tab.simulateContextMenu(params))
        return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    }

    let link = try titles(ContextMenuParams(location: .zero, linkURL: URL(string: "https://b.example/")))
    #expect(link.starts(with: ["Open Link in New Tab", "Open Link in Space", "Copy Link"]))
    #expect(link.last == "Inspect Element")

    let image = try titles(ContextMenuParams(location: .zero, mediaKind: .image,
                                             mediaURL: URL(string: "https://a.example/cat.png")))
    #expect(image.starts(with: ["Open Image in New Tab", "Save Image As…", "Copy Image", "Copy Image Address"]))

    let selection = try titles(ContextMenuParams(location: .zero, selectionText: "arc browser", canCopy: true))
    #expect(selection == ["Copy", "Search for \u{201C}arc browser\u{201D}", "Inspect Element"])

    let editable = try titles(ContextMenuParams(location: .zero, isEditable: true, canPaste: true,
                                                misspelledWord: "teh", spellingSuggestions: ["the", "ten"]))
    #expect(editable.starts(with: ["the", "ten", "Cut", "Copy", "Paste"]))

    let page = try titles(ContextMenuParams(location: .zero))
    #expect(page == ["Back", "Forward", "Reload", "Copy Page URL", "Print…", "Inspect Element"])

    // Inspect Element opens DevTools; Open Link in New Tab opens a background tab.
    let menu = try #require(tab.simulateContextMenu(ContextMenuParams(location: .zero, linkURL: URL(string: "https://b.example/"))))
    menu.performActionForItem(at: menu.indexOfItem(withTitle: "Inspect Element"))
    #expect(tab.devToolsShown == 1)
    let active = harness.tabs.activeItemID
    menu.performActionForItem(at: 0)
    for _ in 0..<50 where harness.tabs.tabStates.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(harness.tabs.activeItemID == active)
    let today = try await harness.store.contents(of: #require(harness.tabs.activeSpaceID)).today
    #expect(today.count == 2)
    harness.tabs.stop()
}

@MainActor
@Test func savedImagesAreQuarantined() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let harness = try await Harness()
    var menu = harness.essentials.contextMenu
    menu.fetch = { _ in Data([0x89, 0x50, 0x4E, 0x47]) }
    let target = directory.appendingPathComponent("cat.png")
    await menu.save(URL(string: "https://a.example/cat.png")!, to: target, page: URL(string: "https://a.example/"))
    #expect(FileManager.default.fileExists(atPath: target.path))
    #expect(hasQuarantine(target))
    harness.tabs.stop()
}

func hasQuarantine(_ file: URL) -> Bool {
    getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0) > 0
}
