import AppKit
@testable import AppShell
import Testing

private let optionCommandN = KeyboardShortcut("n", modifiers: [.command, .option])

@MainActor
private func newTab(_ shortcut: KeyboardShortcut? = KeyboardShortcut("t"), title: String = "New Tab") -> Command {
    Command(id: "tab.new", title: title, shortcut: shortcut, menu: .file) {}
}

@MainActor
@Test func customShortcutReplacesTheDefaultUntilReset() throws {
    let commands = CommandRegistry()
    commands.register(newTab())
    var changes = 0
    commands.onChange = { changes += 1 }

    commands.setShortcut(optionCommandN, for: "tab.new")
    #expect(commands.command("tab.new")?.shortcut == optionCommandN)
    #expect(commands.defaultShortcut(for: "tab.new") == KeyboardShortcut("t"))
    #expect(commands.isShortcutCustomized("tab.new"))
    #expect(changes == 1)
    let item = try #require(ShortcutRegistry(commands: commands).makeMainMenu().item(withTitle: "File")?.submenu?.items.first)
    #expect(item.keyEquivalent == "n")
    #expect(item.keyEquivalentModifierMask == [.command, .option])

    commands.resetShortcut(for: "tab.new")
    #expect(commands.command("tab.new")?.shortcut == KeyboardShortcut("t"))
    #expect(!commands.isShortcutCustomized("tab.new"))
    #expect(changes == 2)
}

@MainActor
@Test func removedShortcutIsAnOverrideAndTheDefaultIsNot() {
    let commands = CommandRegistry()
    commands.register(newTab())
    commands.setShortcut(nil, for: "tab.new")
    #expect(commands.command("tab.new")?.shortcut == nil)
    #expect(commands.isShortcutCustomized("tab.new"))
    commands.register(newTab())
    #expect(commands.command("tab.new")?.shortcut == nil, "still removed after registering again")

    commands.setShortcut(KeyboardShortcut("t"), for: "tab.new")
    #expect(commands.shortcutOverrides.isEmpty)
    #expect(commands.command("tab.new")?.shortcut == KeyboardShortcut("t"))
}

@MainActor
@Test func customShortcutsHoldWhenCommandsRegisterLaterOrAgain() {
    let commands = CommandRegistry()
    commands.setShortcutOverrides(["tab.new": optionCommandN, "gone": KeyboardShortcut?.none])
    commands.register(newTab())
    #expect(commands.command("tab.new")?.shortcut == optionCommandN)

    // Registered again with a new title and default, as renamed spaces are.
    commands.register(newTab(KeyboardShortcut("k"), title: "Renamed"))
    #expect(commands.command("tab.new")?.title == "Renamed")
    #expect(commands.command("tab.new")?.shortcut == optionCommandN)
    #expect(commands.defaultShortcut(for: "tab.new") == KeyboardShortcut("k"))

    commands.unregister("tab.new")
    #expect(commands.isShortcutCustomized("tab.new"))
    #expect(commands.defaultShortcut(for: "tab.new") == nil)
    commands.register(newTab())
    #expect(commands.command("tab.new")?.shortcut == optionCommandN)

    var changes = 0
    commands.onChange = { changes += 1 }
    commands.resetAllShortcuts()
    #expect(commands.command("tab.new")?.shortcut == KeyboardShortcut("t"))
    #expect(commands.shortcutOverrides.isEmpty)
    #expect(changes == 1)
}

@MainActor
@Test func specialKeysHaveReadableSymbols() {
    func text(_ code: Int) -> String {
        KeyboardShortcut(String(Character(UnicodeScalar(UInt16(code))!))).description
    }
    #expect(KeyboardShortcut("\t", modifiers: [.control, .shift]).description == "⌃⇧⇥")
    #expect(["\r", "\u{8}", "\u{7f}", " "].map { KeyboardShortcut($0).description } == ["⌘↩", "⌘⌫", "⌘⌫", "⌘Space"])
    #expect(text(NSDeleteFunctionKey) == "⌘⌦")
    #expect([NSLeftArrowFunctionKey, NSRightArrowFunctionKey, NSUpArrowFunctionKey, NSDownArrowFunctionKey].map(text)
        == ["⌘←", "⌘→", "⌘↑", "⌘↓"])
}

/// `standardShortcuts` is written by hand; this keeps it equal to the real menu items.
@MainActor
@Test func standardShortcutsMatchTheMenu() {
    let menu = ShortcutRegistry(commands: CommandRegistry()).makeMainMenu()
    var found: [KeyboardShortcut: String] = [:]
    for item in menu.items.flatMap({ $0.submenu?.items ?? [] }) where !item.keyEquivalent.isEmpty {
        found[KeyboardShortcut(item.keyEquivalent, modifiers: item.keyEquivalentModifierMask)] = item.title
    }
    #expect(found.removeValue(forKey: KeyboardShortcut("q")) == "Quit Keystone")
    #expect(found == ShortcutRegistry.standardShortcuts)
}

@MainActor
@Test func shortcutOwnerSkipsTheCommandItself() {
    let commands = CommandRegistry()
    let arrow = KeyboardShortcut(KeyboardShortcut.leftArrowKey)
    commands.register(newTab())
    commands.register(Command(id: "page.back", title: "Back", shortcut: KeyboardShortcut("["),
                              alternateShortcuts: [arrow], menu: .history) {})
    let shortcuts = ShortcutRegistry(commands: commands)
    #expect(shortcuts.owner(of: KeyboardShortcut("t"), excluding: "page.back") == "New Tab")
    #expect(shortcuts.owner(of: KeyboardShortcut("t"), excluding: "tab.new") == nil)
    #expect(shortcuts.owner(of: arrow, excluding: "tab.new") == "Back")
    #expect(shortcuts.owner(of: KeyboardShortcut("c"), excluding: "tab.new") == "Copy")
    #expect(shortcuts.owner(of: optionCommandN, excluding: "tab.new") == nil)

    // A command may take its own alternate; that is no conflict.
    commands.setShortcut(arrow, for: "page.back")
    #expect(shortcuts.conflicts.isEmpty)
}

@MainActor
@Test func remappedQuitStaysTheOnlyQuitItem() throws {
    let commands = CommandRegistry()
    commands.register(Command(id: "app.quit", title: "Quit Keystone", shortcut: KeyboardShortcut("q"), menu: .app,
                              menuGroup: ShortcutRegistry.trailingGroup) {})
    commands.setShortcut(KeyboardShortcut("q", modifiers: [.command, .option]), for: "app.quit")
    let app = try #require(ShortcutRegistry(commands: commands).makeMainMenu().items.first?.submenu)
    let quits = app.items.filter { $0.title.hasPrefix("Quit") }
    #expect(quits.count == 1)
    #expect(quits.first?.keyEquivalent == "q")
    #expect(quits.first?.keyEquivalentModifierMask == [.command, .option])
}
