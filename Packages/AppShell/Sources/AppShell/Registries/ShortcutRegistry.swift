import AppKit

/// Turns commands with a menu location into the menu bar, so every shortcut is
/// also a menu item (discoverable, and handled even while a web page has focus).
@MainActor
public final class ShortcutRegistry {
    private let commands: CommandRegistry
    private let target = CommandMenuTarget()
    /// Order of the top-level menus. Menus not listed here (custom ones) follow
    /// these, and Help always comes last.
    public var menuOrder: [MenuLocation] = [.app, .file, .edit, .view, .history, .tabs, .window, .help]

    public init(commands: CommandRegistry) {
        self.commands = commands
        target.commands = commands
    }

    /// Shortcuts used by more than one command (a programming error to fix).
    public var conflicts: [KeyboardShortcut: [String]] {
        let pairs = commands.commands.flatMap { command in
            ([command.shortcut].compactMap { $0 } + command.alternateShortcuts).map { ($0, command.id) }
        }
        return Dictionary(grouping: pairs, by: \.0)
            .mapValues { $0.map(\.1) }
            .filter { Set($0.value).count > 1 }
    }

    /// Shortcuts of the standard menu items, which commands cannot take.
    /// Keep in step with `standardItems(before:)` and `standardItems(after:)`.
    public static let standardShortcuts: [KeyboardShortcut: String] = [
        KeyboardShortcut("z"): "Undo",
        KeyboardShortcut("z", modifiers: [.command, .shift]): "Redo",
        KeyboardShortcut("x"): "Cut",
        KeyboardShortcut("c"): "Copy",
        KeyboardShortcut("v"): "Paste",
        KeyboardShortcut("a"): "Select All",
        KeyboardShortcut("m"): "Minimize",
        KeyboardShortcut("w", modifiers: [.command, .shift]): "Close Window",
        KeyboardShortcut("h"): "Hide Keystone",
        KeyboardShortcut("h", modifiers: [.command, .option]): "Hide Others",
    ]

    /// The title of the standard menu item or of the command (other than `commandID`)
    /// that uses `shortcut`, if any.
    public func owner(of shortcut: KeyboardShortcut, excluding commandID: String) -> String? {
        if let standard = Self.standardShortcuts[shortcut] { return standard }
        return commands.commands.first {
            $0.id != commandID && ($0.shortcut == shortcut || $0.alternateShortcuts.contains(shortcut))
        }?.title
    }

    /// The command bound to `shortcut`, if any.
    public func command(for shortcut: KeyboardShortcut) -> Command? {
        commands.commands.first { $0.shortcut == shortcut || $0.alternateShortcuts.contains(shortcut) }
    }

    /// Builds the main menu: standard items (Hide, Quit, text editing,
    /// Minimize…) plus every command in its menu, grouped and sorted.
    public func makeMainMenu(appName: String = "Keystone") -> NSMenu {
        let main = NSMenu()
        let grouped = Dictionary(grouping: commands.commands.filter { $0.menu != nil }) { $0.menu! }
        var order = menuOrder
        for location in grouped.keys where !order.contains(location) { order.append(location) }
        // Help is always the last menu, after the custom ones (Spaces, Format).
        order.removeAll { $0 == .help }
        order.append(.help)
        for location in order {
            let menu = NSMenu(title: location == .app ? appName : location.title)
            standardItems(before: location, appName: appName).forEach(menu.addItem)
            let groups = Dictionary(grouping: grouped[location] ?? [], by: \.menuGroup).sorted { $0.key < $1.key }
            // Groups from `trailingGroup` on go after the standard trailing items (Quit).
            for (_, items) in groups where items[0].menuGroup < Self.trailingGroup {
                addGroup(items, to: menu)
            }
            let trailing = standardItems(after: location, appName: appName)
            if !trailing.isEmpty, menu.numberOfItems > 0 { menu.addItem(.separator()) }
            trailing.forEach(menu.addItem)
            for (_, items) in groups where items[0].menuGroup >= Self.trailingGroup {
                addGroup(items, to: menu)
            }
            guard menu.numberOfItems > 0 else { continue }
            let holder = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
            if location == .window { NSApplication.shared.windowsMenu = menu }
            if location == .help { NSApplication.shared.helpMenu = menu }
        }
        return main
    }

    /// Commands with `menuGroup >= trailingGroup` go at the end of their menu.
    public static let trailingGroup = 100

    private func addGroup(_ commands: [Command], to menu: NSMenu) {
        if menu.numberOfItems > 0, menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        for command in commands {
            menu.addItem(item(for: command))
            // Hidden items for the extra shortcuts: they answer to the key but never show.
            for (index, shortcut) in command.alternateShortcuts.enumerated() {
                menu.addItem(alternateItem(for: command, shortcut: shortcut, index: index))
                // The target, as the menu's delegate, takes the key away while text is edited.
                menu.delegate = target
            }
        }
    }

    private func alternateItem(for command: Command, shortcut: KeyboardShortcut, index: Int) -> NSMenuItem {
        let item = AlternateShortcutMenuItem(title: command.title, action: #selector(CommandMenuTarget.run(_:)),
                                             keyEquivalent: shortcut.key)
        item.keyEquivalentModifierMask = shortcut.modifiers
        item.target = target
        item.representedObject = command.id
        item.identifier = NSUserInterfaceItemIdentifier("\(command.id).alternate.\(index)")
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    private func item(for command: Command) -> NSMenuItem {
        let item = NSMenuItem(title: command.title, action: #selector(CommandMenuTarget.run(_:)),
                              keyEquivalent: command.shortcut?.key ?? "")
        item.keyEquivalentModifierMask = command.shortcut?.modifiers ?? []
        item.target = target
        item.representedObject = command.id
        item.identifier = NSUserInterfaceItemIdentifier(command.id)
        return item
    }

    private func standardItems(before location: MenuLocation, appName: String) -> [NSMenuItem] {
        switch location {
        case .app:
            let about = NSMenuItem(title: "About \(appName)",
                                   action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
            return [about]
        case .edit:
            return [
                NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
                shifted(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")),
                .separator(),
                NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
                NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
                NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
                NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
            ]
        case .window:
            return [
                NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
                NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""),
                shifted(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")),
            ]
        default:
            return []
        }
    }

    private func standardItems(after location: MenuLocation, appName: String) -> [NSMenuItem] {
        guard location == .app else { return [] }
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)),
                                    keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        var items = [
            NSMenuItem(title: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
            hideOthers,
            NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""),
        ]
        // A registered quit command (one that saves first) replaces the standard Quit, whatever
        // its shortcut is now; so does any other command on ⌘Q.
        if commands.command("app.quit") == nil, command(for: KeyboardShortcut("q")) == nil {
            let quit = NSMenuItem(title: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)),
                                  keyEquivalent: "q")
            items += [.separator(), quit]
        }
        return items
    }

    private func shifted(_ item: NSMenuItem) -> NSMenuItem {
        item.keyEquivalentModifierMask = [.command, .shift]
        return item
    }
}

/// A hidden menu item for one of `Command.alternateShortcuts`. It remembers its key so
/// `CommandMenuTarget` can clear the key equivalent while text is edited and put it back after.
final class AlternateShortcutMenuItem: NSMenuItem {
    let shortcutKey: String

    override init(title: String, action: Selector?, keyEquivalent: String) {
        shortcutKey = keyEquivalent
        super.init(title: title, action: action, keyEquivalent: keyEquivalent)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// Runs commands from menu items and enables them through `isEnabled`. As the delegate of
/// menus holding alternate shortcuts, it keeps those keys from matching while a native
/// text view has focus, so keys such as ⌘← edit the text instead.
@MainActor
final class CommandMenuTarget: NSObject, NSMenuItemValidation, NSMenuDelegate {
    weak var commands: CommandRegistry?
    /// The responder keys go to; replaced in tests, which have no key window.
    var focusedResponder: @MainActor () -> NSResponder? = { (NSApp as NSApplication?)?.keyWindow?.firstResponder }

    @objc func run(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        commands?.perform(id)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let id = menuItem.representedObject as? String, let command = commands?.command(id) else { return false }
        return command.isEnabled()
    }

    /// Called before the menu is searched for a key equivalent. A disabled item still
    /// swallows its key, so instead the alternate items lose their key while a native text
    /// view (field editor, TextEditor) has focus. Returning false lets the normal search run.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent,
                              target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        updateAlternateKeys(in: menu)
        return false
    }

    func updateAlternateKeys(in menu: NSMenu) {
        let editingText = focusedResponder() is NSTextView
        for case let item as AlternateShortcutMenuItem in menu.items {
            item.keyEquivalent = editingText ? "" : item.shortcutKey
        }
    }
}
