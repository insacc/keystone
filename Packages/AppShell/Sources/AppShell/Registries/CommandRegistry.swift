import AppKit

/// A keyboard shortcut: a key equivalent plus modifiers, as NSMenuItem uses them.
public struct KeyboardShortcut: Hashable, Sendable, CustomStringConvertible {
    /// Lowercase character or special key equivalent ("t", "[", "\u{8}").
    public var key: String
    public var modifiers: NSEvent.ModifierFlags

    public init(_ key: String, modifiers: NSEvent.ModifierFlags = [.command]) {
        self.key = key.lowercased()
        self.modifiers = modifiers.intersection([.command, .shift, .option, .control])
    }

    /// The key equivalent of the Left Arrow key (NSMenuItem's form).
    public static let leftArrowKey = String(Character(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!))

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.modifiers.rawValue == rhs.modifiers.rawValue
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(modifiers.rawValue)
    }

    /// "⇧⌘T"
    public var description: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + (Self.keySymbols[key] ?? key.uppercased())
    }

    /// How keys without a printable character are shown.
    private static let keySymbols: [String: String] = [
        "\t": "⇥",
        "\r": "↩",
        "\u{8}": "⌫",
        "\u{7f}": "⌫",
        " ": "Space",
        functionKey(NSDeleteFunctionKey): "⌦",
        functionKey(NSLeftArrowFunctionKey): "←",
        functionKey(NSRightArrowFunctionKey): "→",
        functionKey(NSUpArrowFunctionKey): "↑",
        functionKey(NSDownArrowFunctionKey): "↓",
    ]

    private static func functionKey(_ code: Int) -> String {
        String(Character(UnicodeScalar(UInt16(code))!))
    }
}

/// Which top-level menu a command appears in.
public enum MenuLocation: Hashable, Sendable {
    case app, file, edit, view, history, tabs, window, help
    case custom(String)

    public var title: String {
        switch self {
        case .app: "Keystone"
        case .file: "File"
        case .edit: "Edit"
        case .view: "View"
        case .history: "History"
        case .tabs: "Tabs"
        case .window: "Window"
        case .help: "Help"
        case .custom(let title): title
        }
    }
}

/// Something the user can do: from the command bar, a shortcut or the menu bar.
@MainActor
public struct Command: Identifiable {
    public let id: String
    public var title: String
    /// Extra words the command bar matches.
    public var keywords: [String]
    public var shortcut: KeyboardShortcut?
    /// More shortcuts that run the command. They stay out of sight (menu, command bar,
    /// Settings) and give way to a focused native text field, where they may be text-editing keys.
    public var alternateShortcuts: [KeyboardShortcut]
    /// Menu to list it in; nil keeps it out of the menu bar (command bar only).
    public var menu: MenuLocation?
    /// Groups commands within a menu; separators go between groups.
    public var menuGroup: Int
    public var isEnabled: @MainActor () -> Bool
    public var action: @MainActor () -> Void

    public init(id: String, title: String, keywords: [String] = [], shortcut: KeyboardShortcut? = nil,
                alternateShortcuts: [KeyboardShortcut] = [],
                menu: MenuLocation? = nil, menuGroup: Int = 0, isEnabled: @escaping @MainActor () -> Bool = { true },
                action: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.shortcut = shortcut
        self.alternateShortcuts = alternateShortcuts
        self.menu = menu
        self.menuGroup = menuGroup
        self.isEnabled = isEnabled
        self.action = action
    }
}

/// Every command, by id. Feeds the command bar and (through ShortcutRegistry) the menu bar.
@MainActor
public final class CommandRegistry {
    public private(set) var commands: [Command] = []
    /// Called after every change (the menu bar rebuilds itself).
    public var onChange: (() -> Void)?
    /// The user's shortcut choices by command id (Settings › Shortcuts).
    /// A `.some(nil)` value means "no shortcut". Kept for ids not registered (yet).
    public private(set) var shortcutOverrides: [String: KeyboardShortcut?] = [:]
    /// The shortcut each command was registered with, by id.
    private var defaultShortcuts: [String: KeyboardShortcut?] = [:]

    public init() {}

    /// Adds or replaces (same id) a command. The user's shortcut for it, if any, wins.
    public func register(_ command: Command) {
        var command = command
        defaultShortcuts.updateValue(command.shortcut, forKey: command.id)
        if let custom = shortcutOverrides[command.id] { command.shortcut = custom }
        if let index = commands.firstIndex(where: { $0.id == command.id }) {
            commands[index] = command
        } else {
            commands.append(command)
        }
        onChange?()
    }

    public func unregister(_ id: String) {
        commands.removeAll { $0.id == id }
        defaultShortcuts.removeValue(forKey: id)
        onChange?()
    }

    /// Forgets every command, without telling anyone (the registry is going away).
    func removeAll() {
        onChange = nil
        commands.removeAll()
        defaultShortcuts.removeAll()
    }

    public func command(_ id: String) -> Command? {
        commands.first { $0.id == id }
    }

    // MARK: Custom shortcuts

    /// The shortcut the command was registered with.
    public func defaultShortcut(for id: String) -> KeyboardShortcut? {
        defaultShortcuts[id].flatMap { $0 }
    }

    public func isShortcutCustomized(_ id: String) -> Bool {
        shortcutOverrides[id] != nil
    }

    /// Sets the command's shortcut; nil removes it. Choosing the default drops the override.
    public func setShortcut(_ shortcut: KeyboardShortcut?, for id: String) {
        if let original = defaultShortcuts[id], original == shortcut {
            shortcutOverrides.removeValue(forKey: id)
        } else {
            // Not the subscript: assigning nil there would delete the key.
            shortcutOverrides.updateValue(shortcut, forKey: id)
        }
        applyShortcuts()
    }

    /// Puts the command's default shortcut back.
    public func resetShortcut(for id: String) {
        shortcutOverrides.removeValue(forKey: id)
        applyShortcuts()
    }

    public func resetAllShortcuts() {
        setShortcutOverrides([:])
    }

    /// Replaces every override (e.g. loaded from disk) and applies them to registered commands.
    public func setShortcutOverrides(_ overrides: [String: KeyboardShortcut?]) {
        shortcutOverrides = overrides
        applyShortcuts()
    }

    /// Gives every command its override, or else its default, then reports one change.
    private func applyShortcuts() {
        for index in commands.indices {
            let id = commands[index].id
            commands[index].shortcut = shortcutOverrides[id] ?? defaultShortcut(for: id)
        }
        onChange?()
    }

    /// Runs a command if it exists and is enabled. Returns whether it ran.
    @discardableResult
    public func perform(_ id: String) -> Bool {
        guard let command = command(id), command.isEnabled() else { return false }
        command.action()
        return true
    }

    /// Commands matching `query`, best first: title prefix, word prefix, keyword, then subsequence.
    public func search(_ query: String) -> [Command] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return commands }
        return commands
            .compactMap { command -> (Command, Int)? in
                Self.score(command, needle).map { (command, $0) }
            }
            .sorted { $0.1 > $1.1 || ($0.1 == $1.1 && $0.0.title < $1.0.title) }
            .map(\.0)
    }

    private static func score(_ command: Command, _ needle: String) -> Int? {
        let title = command.title.lowercased()
        if title.hasPrefix(needle) { return 100 }
        let words = title.split(separator: " ")
        if words.contains(where: { $0.hasPrefix(needle) }) { return 80 }
        if command.keywords.contains(where: { $0.lowercased().hasPrefix(needle) }) { return 60 }
        if title.contains(needle) { return 40 }
        var remainder = Substring(needle)
        for character in title where character == remainder.first {
            remainder = remainder.dropFirst()
            if remainder.isEmpty { return 20 }
        }
        return nil
    }
}
