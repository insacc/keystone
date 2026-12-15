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
        let pairs = commands.commands.compactMap { command in command.shortcut.map { ($0, command.id) } }
        return Dictionary(grouping: pairs, by: \.0)
            .mapValues { $0.map(\.1) }
            .filter { $0.value.count > 1 }
    }

    /// The command bound to `shortcut`, if any.
    public func command(for shortcut: KeyboardShortcut) -> Command? {
        commands.commands.first { $0.shortcut == shortcut }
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
        commands.forEach { menu.addItem(item(for: $0)) }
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
        // A registered ⌘Q command (e.g. one that saves first) replaces the standard Quit.
        if command(for: KeyboardShortcut("q")) == nil {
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

/// Runs commands from menu items and enables them through `isEnabled`.
@MainActor
final class CommandMenuTarget: NSObject, NSMenuItemValidation {
    weak var commands: CommandRegistry?

    @objc func run(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        commands?.perform(id)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let id = menuItem.representedObject as? String, let command = commands?.command(id) else { return false }
        return command.isEnabled()
    }
}
