import AppKit
@testable import AppShell
import SwiftUI
import Testing

@MainActor
@Test func commandsRunOnlyWhenEnabled() {
    let registry = CommandRegistry()
    final class Flag { var value = false }
    var runs = 0
    let enabled = Flag()
    registry.register(Command(id: "x", title: "X", isEnabled: { enabled.value }, action: { runs += 1 }))
    #expect(!registry.perform("x"))
    enabled.value = true
    #expect(registry.perform("x"))
    #expect(!registry.perform("missing"))
    #expect(runs == 1)
}

@MainActor
@Test func registeringTheSameIDReplaces() {
    let registry = CommandRegistry()
    var changes = 0
    registry.onChange = { changes += 1 }
    registry.register(Command(id: "x", title: "Old") {})
    registry.register(Command(id: "x", title: "New") {})
    #expect(registry.commands.map(\.title) == ["New"])
    registry.unregister("x")
    #expect(registry.commands.isEmpty)
    #expect(changes == 3)
}

@MainActor
@Test func commandSearchRanksPrefixFirst() {
    let registry = CommandRegistry()
    registry.register(Command(id: "a", title: "Close Tab") {})
    registry.register(Command(id: "b", title: "Reopen Closed Tab") {})
    registry.register(Command(id: "c", title: "Copy URL", keywords: ["link"]) {})
    registry.register(Command(id: "d", title: "New Tab") {})
    #expect(registry.search("clo").map(\.id) == ["a", "b"])
    #expect(registry.search("link").map(\.id) == ["c"])
    #expect(registry.search("nwt").map(\.id) == ["d"])
    #expect(registry.search("tab").map(\.id) == ["a", "d", "b"])
    #expect(registry.search("").count == 4)
    #expect(registry.search("zzz").isEmpty)
}

@MainActor
@Test func shortcutsDescribeThemselves() {
    #expect(KeyboardShortcut("T", modifiers: [.command, .shift]).description == "⇧⌘T")
    #expect(KeyboardShortcut("t") == KeyboardShortcut("T", modifiers: [.command, .capsLock]))
}

@MainActor
@Test func menuBarListsEveryCommandWithItsShortcut() throws {
    let commands = CommandRegistry()
    var ran = [String]()
    commands.register(Command(id: "tab.new", title: "New Tab", shortcut: KeyboardShortcut("t"), menu: .file) {
        ran.append("new")
    })
    commands.register(Command(id: "tab.close", title: "Close Tab", shortcut: KeyboardShortcut("w"), menu: .file,
                              menuGroup: 1, isEnabled: { false }, action: {}))
    commands.register(Command(id: "palette.only", title: "Palette Only") {})
    commands.register(Command(id: "extra", title: "Extra", menu: .custom("Extras")) {})
    let shortcuts = ShortcutRegistry(commands: commands)
    let menu = shortcuts.makeMainMenu()

    let titles = menu.items.map(\.title)
    #expect(titles == ["Keystone", "File", "Edit", "Window", "Extras"])
    let file = try #require(menu.item(withTitle: "File")?.submenu)
    #expect(file.items.map(\.title) == ["New Tab", "", "Close Tab"])
    let newTab = file.items[0]
    #expect(newTab.keyEquivalent == "t")
    #expect(newTab.keyEquivalentModifierMask == [.command])
    #expect(file.items[1].isSeparatorItem)

    let target = try #require(newTab.target as? CommandMenuTarget)
    #expect(target.validateMenuItem(newTab))
    #expect(!target.validateMenuItem(file.items[2]))
    target.run(newTab)
    #expect(ran == ["new"])

    let app = try #require(menu.item(withTitle: "Keystone")?.submenu)
    #expect(app.items.last?.title == "Quit Keystone")
    #expect(menu.items.allSatisfy { $0.title != "Palette Only" })
}

@MainActor
@Test func helpIsTheLastMenu() {
    let commands = CommandRegistry()
    commands.register(Command(id: "help", title: "Send Feedback", menu: .help) {})
    commands.register(Command(id: "extra", title: "Extra", menu: .custom("Extras")) {})
    let shortcuts = ShortcutRegistry(commands: commands)
    #expect(shortcuts.makeMainMenu().items.map(\.title) == ["Keystone", "Edit", "Window", "Extras", "Help"])

    // Also when a caller's order puts it elsewhere or leaves it out.
    shortcuts.menuOrder = [.app, .help, .edit]
    #expect(shortcuts.makeMainMenu().items.map(\.title) == ["Keystone", "Edit", "Extras", "Help"])
    shortcuts.menuOrder = [.app, .edit]
    #expect(shortcuts.makeMainMenu().items.map(\.title) == ["Keystone", "Edit", "Extras", "Help"])
}

@MainActor
@Test func registeredQuitReplacesTheStandardOne() throws {
    let commands = CommandRegistry()
    commands.register(Command(id: "app.quit", title: "Quit Keystone", shortcut: KeyboardShortcut("q"), menu: .app,
                              menuGroup: ShortcutRegistry.trailingGroup) {})
    let app = try #require(ShortcutRegistry(commands: commands).makeMainMenu().items.first?.submenu)
    let quits = app.items.filter { $0.keyEquivalent == "q" }
    #expect(quits.count == 1)
    #expect(quits.first?.representedObject as? String == "app.quit")
    #expect(app.items.last === quits.first)
}

@MainActor
@Test func shortcutConflictsAreReported() {
    let commands = CommandRegistry()
    commands.register(Command(id: "a", title: "A", shortcut: KeyboardShortcut("k")) {})
    commands.register(Command(id: "b", title: "B", shortcut: KeyboardShortcut("k")) {})
    commands.register(Command(id: "c", title: "C", shortcut: KeyboardShortcut("k", modifiers: [.command, .shift])) {})
    let shortcuts = ShortcutRegistry(commands: commands)
    #expect(shortcuts.conflicts == [KeyboardShortcut("k"): ["a", "b"]])
    #expect(shortcuts.command(for: KeyboardShortcut("k", modifiers: [.command, .shift]))?.id == "c")
}

@MainActor
@Test func alternateShortcutsGetHiddenMenuItems() throws {
    let commands = CommandRegistry()
    var ran = [String]()
    let arrow = KeyboardShortcut(KeyboardShortcut.leftArrowKey)
    commands.register(Command(id: "page.back", title: "Back", shortcut: KeyboardShortcut("["),
                              alternateShortcuts: [arrow], menu: .history) { ran.append("back") })
    let shortcuts = ShortcutRegistry(commands: commands)
    let history = try #require(shortcuts.makeMainMenu().item(withTitle: "History")?.submenu)

    #expect(history.items.filter { !$0.isHidden }.map(\.keyEquivalent) == ["["])
    let alternate = try #require(history.items.first { $0.isHidden })
    #expect(alternate.keyEquivalent == KeyboardShortcut.leftArrowKey)
    #expect(alternate.keyEquivalentModifierMask == [.command])
    #expect(alternate.allowsKeyEquivalentWhenHidden)
    #expect(alternate.identifier?.rawValue == "page.back.alternate.0")

    let target = try #require(alternate.target as? CommandMenuTarget)
    #expect(target.validateMenuItem(alternate))
    target.run(alternate)
    #expect(ran == ["back"])
    #expect(shortcuts.command(for: arrow)?.id == "page.back")
}

@MainActor
@Test func alternateShortcutsGiveWayToFocusedTextView() throws {
    let commands = CommandRegistry()
    var ran = [String]()
    commands.register(Command(id: "page.back", title: "Back", shortcut: KeyboardShortcut("["),
                              alternateShortcuts: [KeyboardShortcut(KeyboardShortcut.leftArrowKey)],
                              menu: .history) { ran.append("back") })
    let shortcuts = ShortcutRegistry(commands: commands)  // owns the menu target
    let main = shortcuts.makeMainMenu()
    let history = try #require(main.item(withTitle: "History")?.submenu)
    let target = try #require(history.items.first { $0.isHidden }?.target as? CommandMenuTarget)

    // A text field with the caret at the end, as first responder of an off-screen window.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled],
                          backing: .buffered, defer: true)
    let field = NSTextField(string: "hello world")
    field.frame = NSRect(x: 10, y: 10, width: 200, height: 24)
    window.contentView?.addSubview(field)
    #expect(window.makeFirstResponder(field))
    let editor = try #require(window.firstResponder as? NSTextView)
    editor.setSelectedRange(NSRange(location: 11, length: 0))
    target.focusedResponder = { editor }

    func commandArrow() -> NSEvent? {
        let arrow = KeyboardShortcut.leftArrowKey
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .function, .numericPad],
                                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: arrow,
                                charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: 123)
    }
    // AppKit's order: the menu first, then keyDown if the menu passed.
    let event = try #require(commandArrow())
    let handled = main.performKeyEquivalent(with: event)
    #expect(!handled)
    if !handled { editor.keyDown(with: event) }
    #expect(ran.isEmpty)
    #expect(editor.selectedRange().location == 0)

    // ⌘[ is not an alternate: it still runs Back while the field has focus.
    let bracket = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "[", charactersIgnoringModifiers: "[",
                                                isARepeat: false, keyCode: 33))
    #expect(main.performKeyEquivalent(with: bracket))
    #expect(ran == ["back"])

    // Once no text view has focus, ⌘← runs Back again.
    target.focusedResponder = { nil }
    #expect(main.performKeyEquivalent(with: try #require(commandArrow())))
    #expect(ran == ["back", "back"])
    withExtendedLifetime(shortcuts) {}
}

@MainActor
@Test func alternateShortcutsCountInConflicts() {
    let commands = CommandRegistry()
    commands.register(Command(id: "a", title: "A", shortcut: KeyboardShortcut("k")) {})
    commands.register(Command(id: "b", title: "B", alternateShortcuts: [KeyboardShortcut("k")]) {})
    #expect(ShortcutRegistry(commands: commands).conflicts == [KeyboardShortcut("k"): ["a", "b"]])
}

@MainActor
@Test func settingsPanesSortByOrder() {
    let registry = SettingsPaneRegistry()
    registry.register(SettingsSection(id: "late", tab: .advanced, title: "Late", order: 0) { Text("L") })
    registry.register(SettingsSection(id: "b", tab: .general, title: "B", icon: "b.circle", order: 10) { Text("B") })
    registry.register(SettingsSection(id: "a", tab: .general, title: "A", icon: "a.circle", order: 20) { Text("A") })
    registry.register(SettingsSection(id: "first", tab: .general, order: 0) { Text("F") })
    #expect(registry.sections.map(\.id) == ["first", "b", "a", "late"])
    #expect(registry.sections(in: .general).map(\.id) == ["first", "b", "a"])
    #expect(registry.tabs == [.general, .advanced], "tabs without sections are left out")

    registry.register(SettingsSection(id: "b", tab: .advanced, title: "B", order: 10) { Text("B") })
    #expect(registry.sections.map(\.id) == ["first", "a", "late", "b"], "the same id replaces")
}

@MainActor
@Test func settingsTabForIDPrefersTabsOverSections() {
    let registry = SettingsPaneRegistry()
    registry.register(SettingsSection(id: "links", tab: .advanced, title: "Odd one") { Text("L") })
    registry.register(SettingsSection(id: "remoteControl", tab: .advanced, title: "Remote Control") { Text("R") })
    #expect(registry.tab(for: "links") == .links)
    #expect(registry.tab(for: "remoteControl") == .advanced)
    #expect(registry.tab(for: "unknown") == nil)
}

@MainActor
@Test func sidebarSectionsFilterByPlacement() {
    let registry = SidebarSectionRegistry()
    registry.register(SidebarSection(id: "fav", placement: .top) { Text("F") })
    registry.register(SidebarSection(id: "archive", placement: .bottomBar, order: 2) { Text("A") })
    registry.register(SidebarSection(id: "downloads", placement: .bottomBar, order: 1) { Text("D") })
    #expect(registry.sections(in: .top).map(\.id) == ["fav"])
    #expect(registry.sections(in: .bottomBar).map(\.id) == ["downloads", "archive"])
    registry.unregister("fav")
    #expect(registry.sections(in: .top).isEmpty)
}

@MainActor
@Test func urlBarAccessoriesSortAndReplace() {
    let registry = URLBarAccessoryRegistry()
    registry.register(URLBarAccessory(id: "shield", placement: .trailing, order: 2) { Text("S") })
    registry.register(URLBarAccessory(id: "zoom", placement: .trailing, order: 1) { Text("Z") })
    registry.register(URLBarAccessory(id: "site", placement: .leading) { Text("L") })
    registry.register(URLBarAccessory(id: "zoom", placement: .trailing, order: 3) { Text("Z2") })
    #expect(registry.accessories(in: .leading).map(\.id) == ["site"])
    #expect(registry.accessories(in: .trailing).map(\.id) == ["shield", "zoom"])
    registry.unregister("site")
    #expect(registry.accessories(in: .leading).isEmpty)
}

@MainActor
@Test func registryKeepsFeatureComponentsAlive() {
    final class Components {}
    let registry = FeatureRegistry()
    weak var kept: Components?
    weak var dropped: Components?
    do {
        let components = Components()
        let other = Components()
        registry.keepAlive(components)
        kept = components
        dropped = other
    }
    #expect(kept != nil)
    #expect(dropped == nil)
}

@MainActor
@Test func overlaysSitAboveTheWindowAtTheirAnchor() throws {
    let controller = MainWindowController()
    let window = try #require(controller.window)
    window.setFrame(NSRect(x: 100, y: 100, width: 1000, height: 700), display: false)
    window.layoutIfNeeded()
    let host = OverlayHost()
    host.attach(to: window) { NSRect(x: 300, y: 10, width: 690, height: 680) }

    var dismissed = 0
    host.show("bar", at: .windowCentered(size: CGSize(width: 400, height: 50), top: 100),
              onDismiss: { dismissed += 1 }, content: { Text("Bar") })
    #expect(host.isShowing("bar"))
    let panel = try #require(window.childWindows?.first)
    let content = try #require(window.contentView)
    let expected = window.convertToScreen(content.convert(
        NSRect(x: 300, y: content.bounds.height - 150, width: 400, height: 50), to: nil))
    #expect(panel.frame == expected)
    // A non-activating panel would take keystrokes meant for the app in front.
    #expect(!panel.styleMask.contains(.nonactivatingPanel))

    let page = try #require(host.screenFrame(for: .pageTopTrailing(size: CGSize(width: 100, height: 40), inset: 10)))
    let pageExpected = window.convertToScreen(content.convert(NSRect(x: 880, y: 640, width: 100, height: 40), to: nil))
    #expect(page == pageExpected)

    host.hide("bar")
    #expect(!host.isShowing("bar"))
    #expect(window.childWindows?.isEmpty ?? true)
    #expect(dismissed == 1)

    host.show("a", at: .pageCentered(size: CGSize(width: 10, height: 10)), options: .init(takesFocus: false)) { Text("") }
    host.show("b", at: .page(CGRect(x: 0, y: 0, width: 10, height: 10))) { Text("") }
    #expect(Set(host.visibleIDs) == ["a", "b"])
    host.hideAll()
    #expect(host.visibleIDs.isEmpty)
}

/// The hover-revealed sidebar closes while the command bar has focus; the window must not take it.
@MainActor
@Test func hidingAnOverlayWithoutFocusLeavesFocusAlone() {
    let window = KeyCountingWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                                   backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = OverlayHost()
    host.attach(to: window) { .zero }
    host.show("sidebar", at: .window(CGRect(x: 0, y: 0, width: 100, height: 300))) { Text("") }
    host.show("bar", at: .windowCentered(size: CGSize(width: 100, height: 50), top: 10)) { Text("") }
    host.hide("sidebar")
    #expect(window.makeKeyCalls == 0)
    #expect(host.visibleIDs == ["bar"])
    host.hideAll()
}

private final class KeyCountingWindow: NSWindow {
    var makeKeyCalls = 0

    override func makeKey() {
        makeKeyCalls += 1
        super.makeKey()
    }
}
