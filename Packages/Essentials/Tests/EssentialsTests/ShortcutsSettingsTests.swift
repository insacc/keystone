import AppKit
import AppShell
import BrowserCore
@testable import Essentials
import Foundation
import Testing

/// The editor over a small command set, with keys sent through NSApplication as real ones are.
@MainActor
private final class EditorHarness {
    let commands = CommandRegistry()
    let shortcuts: ShortcutRegistry
    let store: BrowserStore
    let editor: ShortcutsEditor
    let settingsWindow = EditorHarness.makeWindow()
    let browserWindow = EditorHarness.makeWindow()
    var ran: [String] = []

    init(store: BrowserStore? = nil) throws {
        self.store = try store ?? BrowserStore.inMemory()
        shortcuts = ShortcutRegistry(commands: commands)
        editor = ShortcutsEditor(commands: commands, shortcuts: shortcuts, store: self.store)
        editor.recordingWindow = { [settingsWindow] in settingsWindow }
        add("tab.new", "New Tab", KeyboardShortcut("t"))
        add("address.focus", "Open Location…", KeyboardShortcut("l"))
        add("page.exportPDF", "Export as PDF…", nil)
        add("hidden.shortcut", "Hidden", KeyboardShortcut("j"), menu: nil)
        add("palette.only", "Palette Only", nil, menu: nil)
        editor.refresh()
    }

    private func add(_ id: String, _ title: String, _ shortcut: KeyboardShortcut?, menu: MenuLocation? = .file) {
        commands.register(Command(id: id, title: title, shortcut: shortcut, menu: menu) { [weak self] in self?.ran.append(id) })
    }

    /// Never ordered in, so nothing shows on screen.
    private static func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    func row(_ id: String) throws -> ShortcutsEditor.Row {
        try #require(editor.rows.first { $0.id == id })
    }

    /// Sends a key through the event monitors, then the menu bar.
    func press(_ characters: String, _ flags: NSEvent.ModifierFlags, code: UInt16 = 0, isRepeat: Bool = false,
               in window: NSWindow? = nil) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: (window ?? settingsWindow).windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code))
        let app = NSApplication.shared
        app.mainMenu = shortcuts.makeMainMenu()
        defer { app.mainMenu = nil }
        app.sendEvent(event)
    }
}

// Serialized: the tests share NSApplication's event monitors and main menu.
@MainActor
@Suite(.serialized)
struct ShortcutsSettingsTests {
    @Test func listsMenuCommandsAndShortcuts() throws {
        let harness = try EditorHarness()
        #expect(harness.editor.rows.map(\.title) == ["Export as PDF…", "Hidden", "New Tab", "Open Location…"])
        #expect(try harness.row("page.exportPDF").shortcut == nil)
        #expect(try harness.row("page.exportPDF").isEditable)
        #expect(try !harness.row("hidden.shortcut").isEditable)
        #expect(!harness.editor.hasOverrides)
        #expect(harness.editor.conflicts.isEmpty)
    }

    @Test func recordedShortcutTakesOverAtOnceAndResets() throws {
        let harness = try EditorHarness()
        harness.editor.startRecording(id: "tab.new")
        #expect(harness.editor.recordingID == "tab.new")
        try harness.press("n", [.command, .option])
        #expect(harness.editor.recordingID == nil)
        #expect(try harness.row("tab.new").shortcut?.description == "⌥⌘N")
        #expect(try harness.row("tab.new").isCustomized)
        #expect(harness.editor.hasOverrides)
        #expect(harness.ran.isEmpty)

        try harness.press("t", .command, in: harness.browserWindow)
        #expect(harness.ran.isEmpty)
        try harness.press("n", [.command, .option], in: harness.browserWindow)
        #expect(harness.ran == ["tab.new"])

        harness.editor.reset(id: "tab.new")
        #expect(try harness.row("tab.new").shortcut == KeyboardShortcut("t"))
        #expect(try !harness.row("tab.new").isCustomized)
        try harness.press("t", .command, in: harness.browserWindow)
        #expect(harness.ran == ["tab.new", "tab.new"])
    }

    @Test func commandWithoutShortcutCanGetOne() throws {
        let harness = try EditorHarness()
        harness.editor.startRecording(id: "page.exportPDF")
        try harness.press("e", [.command, .option])
        try harness.press("e", [.command, .option], in: harness.browserWindow)
        #expect(harness.ran == ["page.exportPDF"])
    }

    @Test func clearedShortcutStopsWorking() throws {
        let harness = try EditorHarness()
        harness.editor.clear(id: "tab.new")
        #expect(try harness.row("tab.new").shortcut == nil)
        #expect(try harness.row("tab.new").isCustomized)
        try harness.press("t", .command, in: harness.browserWindow)
        #expect(harness.ran.isEmpty)
    }

    @Test func takenShortcutsAreRefusedAndRecordingGoesOn() throws {
        let harness = try EditorHarness()
        harness.editor.startRecording(id: "tab.new")
        try harness.press("l", .command)
        #expect(harness.editor.message == "⌘L is already used by Open Location….")
        #expect(harness.editor.recordingID == "tab.new")
        try harness.press("c", .command)
        #expect(harness.editor.message == "⌘C is used by Copy and can't be reassigned.")
        #expect(harness.editor.recordingID == "tab.new")
        #expect(harness.commands.shortcutOverrides.isEmpty)
        #expect(harness.ran.isEmpty)

        // Still listening: a free one is taken, and the message goes.
        try harness.press("k", .command)
        #expect(try harness.row("tab.new").shortcut == KeyboardShortcut("k"))
        #expect(harness.editor.message == nil)
    }

    @Test(arguments: [NSEvent.ModifierFlags(), .option, .shift])
    func keysWithoutCommandOrControlAreRefused(flags: NSEvent.ModifierFlags) throws {
        let harness = try EditorHarness()
        harness.editor.startRecording(id: "tab.new")
        try harness.press("k", flags)
        #expect(harness.editor.message == "Shortcuts need ⌘ or ⌃.")
        #expect(harness.editor.recordingID == "tab.new")
        #expect(harness.commands.shortcutOverrides.isEmpty)
        harness.editor.stopRecording()
    }

    @Test func escapeCancels() throws {
        let harness = try EditorHarness()
        harness.editor.startRecording(id: "tab.new")
        try harness.press("\u{1b}", .command, code: 53)
        #expect(harness.editor.recordingID == nil)
        #expect(try harness.row("tab.new").shortcut == KeyboardShortcut("t"))
        #expect(harness.commands.shortcutOverrides.isEmpty)
    }

    @Test func keyInAnotherWindowCancelsAndStillWorks() throws {
        let harness = try EditorHarness()
        harness.editor.startRecording(id: "address.focus")
        try harness.press("t", .command, in: harness.browserWindow)
        #expect(harness.ran == ["tab.new"])
        #expect(harness.editor.recordingID == nil)
        #expect(harness.commands.shortcutOverrides.isEmpty)
    }

    @Test func heldKeysAreIgnored() throws {
        let harness = try EditorHarness()
        harness.editor.startRecording(id: "tab.new")
        try harness.press("k", .command, isRepeat: true)
        #expect(harness.editor.recordingID == "tab.new")
        #expect(harness.commands.shortcutOverrides.isEmpty)
        harness.editor.stopRecording()
    }

    /// Characters as AppKit reports them, and the key equivalent that matches them.
    @Test func keysAreStoredInTheMenusForm() throws {
        let harness = try EditorHarness()
        func record(_ characters: String, _ flags: NSEvent.ModifierFlags, code: UInt16 = 0) throws -> KeyboardShortcut? {
            harness.editor.startRecording(id: "tab.new")
            try harness.press(characters, flags, code: code)
            return try harness.row("tab.new").shortcut
        }
        let upArrow = String(Character(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!))
        #expect(try record("\u{19}", [.control, .shift], code: 48)?.description == "⌃⇧⇥")
        #expect(try record("K", [.command, .shift]) == KeyboardShortcut("k", modifiers: [.command, .shift]))
        #expect(try record("+", [.command, .shift]) == KeyboardShortcut("+"))
        #expect(try record("\u{7f}", .command, code: 51) == KeyboardShortcut("\u{8}"))
        #expect(try record(upArrow, [.command, .shift, .function, .numericPad], code: 126)
            == KeyboardShortcut(upArrow, modifiers: [.command, .shift]))
    }

    @Test func shortcutsSurviveARelaunch() async throws {
        let first = try EditorHarness()
        first.editor.startRecording(id: "tab.new")
        try first.press("n", [.command, .option])
        first.editor.clear(id: "address.focus")
        await first.editor.saving?.value

        let second = try EditorHarness(store: first.store)
        await second.editor.load()
        #expect(try second.row("tab.new").shortcut?.description == "⌥⌘N")
        #expect(try second.row("address.focus").shortcut == nil)
        #expect(try second.row("address.focus").isCustomized)

        second.editor.restoreDefaults()
        #expect(!second.editor.hasOverrides)
        #expect(try second.row("address.focus").shortcut == KeyboardShortcut("l"))
        await second.editor.saving?.value
        let third = try EditorHarness(store: first.store)
        await third.editor.load()
        #expect(third.commands.shortcutOverrides.isEmpty)
        #expect(try third.row("tab.new").shortcut == KeyboardShortcut("t"))
    }

    @Test func damagedSettingsAreSkipped() async throws {
        let harness = try EditorHarness()
        try await harness.store.setSetting(StoredShortcutOverride.settingKey, to: [
            "tab.new": StoredShortcutOverride(key: "", modifiers: NSEvent.ModifierFlags.command.rawValue),
            "address.focus": StoredShortcutOverride(key: "k", modifiers: NSEvent.ModifierFlags.option.rawValue),
            "page.exportPDF": StoredShortcutOverride(KeyboardShortcut("e", modifiers: [.control])),
        ])
        await harness.editor.load()
        #expect(Set(harness.commands.shortcutOverrides.keys) == ["page.exportPDF"])

        try await harness.store.setSetting(StoredShortcutOverride.settingKey, to: "nonsense")
        let other = try EditorHarness(store: harness.store)
        await other.editor.load()
        #expect(other.commands.shortcutOverrides.isEmpty)
    }

    @Test func featureLoadsSavedShortcutsAtLaunch() async throws {
        let store = try BrowserStore.inMemory()
        let custom = KeyboardShortcut("n", modifiers: [.command, .option])
        try await store.setSetting(StoredShortcutOverride.settingKey, to: ["tab.new": StoredShortcutOverride(custom)])
        let harness = try await Harness(store: store)
        let commands = harness.shell.registry.commands
        for _ in 0..<100 where commands.command("tab.new")?.shortcut != custom { try await Task.sleep(for: .milliseconds(10)) }
        #expect(commands.command("tab.new")?.shortcut == custom)
        harness.tabs.stop()
    }
}
