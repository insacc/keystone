import AppKit
import AppShell
import BrowserCore
import Observation
import SwiftUI

/// SwiftUI has a type of the same name.
typealias KeyboardShortcut = AppShell.KeyboardShortcut

/// A custom shortcut as saved in the settings table; `key == nil` means "no shortcut".
struct StoredShortcutOverride: Codable, Equatable {
    static let settingKey = "shortcuts.overrides"

    var key: String?
    var modifiers: UInt

    init(key: String?, modifiers: UInt) {
        self.key = key
        self.modifiers = modifiers
    }

    init(_ shortcut: KeyboardShortcut?) {
        self.init(key: shortcut?.key, modifiers: shortcut?.modifiers.rawValue ?? 0)
    }

    /// False for entries that could never have been recorded (edited or damaged data).
    var isValid: Bool {
        guard let key else { return true }
        return !key.isEmpty && !flags.isDisjoint(with: [.command, .control])
    }

    var shortcut: KeyboardShortcut? {
        key.map { KeyboardShortcut($0, modifiers: flags) }
    }

    private var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
}

/// Captures the next shortcut typed in a window, before the menu bar sees it.
@MainActor
final class ShortcutRecorder {
    private enum KeyCode {
        static let escape: UInt16 = 53
        /// Keys whose characters change with the modifiers or differ from NSMenuItem's form.
        static let special: [UInt16: String] = [
            48: "\t",
            36: "\r",
            51: "\u{8}",
            49: " ",
            117: String(Character(UnicodeScalar(UInt16(NSDeleteFunctionKey))!)),
        ]
    }

    private struct Session {
        weak var window: NSWindow?
        var onKey: (KeyboardShortcut) -> Void
        var onCancel: () -> Void
        var onInvalid: () -> Void
    }

    private var session: Session?
    nonisolated(unsafe) private var monitor: Any?

    var isRecording: Bool { session != nil }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    /// Records until a shortcut or Escape is typed, or a key goes to another window.
    func start(window: NSWindow?, onKey: @escaping (KeyboardShortcut) -> Void,
               onCancel: @escaping () -> Void, onInvalid: @escaping () -> Void) {
        stop()
        session = Session(window: window, onKey: onKey, onCancel: onCancel, onInvalid: onInvalid)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        session = nil
    }

    /// Returns the event to let it through, nil to swallow it.
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let session else { return event }
        guard event.window === session.window else {
            stop()
            session.onCancel()
            return event
        }
        if event.isARepeat { return nil }
        if event.keyCode == KeyCode.escape {
            stop()
            session.onCancel()
            return nil
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !flags.isDisjoint(with: [.command, .control]) else {
            session.onInvalid()
            return nil
        }
        guard let shortcut = Self.shortcut(for: event, flags: flags) else { return nil }
        stop()
        session.onKey(shortcut)
        return nil
    }

    /// The event as the shortcut NSMenuItem would match.
    private static func shortcut(for event: NSEvent, flags: NSEvent.ModifierFlags) -> KeyboardShortcut? {
        if let special = KeyCode.special[event.keyCode] { return KeyboardShortcut(special, modifiers: flags) }
        guard let characters = event.charactersIgnoringModifiers, let first = characters.first,
              let scalar = characters.unicodeScalars.first else { return nil }
        let isLetter = characters.count == 1 && first.isLetter
        let isFunctionKey = (0xF700...0xF8FF).contains(scalar.value)
        // Other characters are already the shifted form ("+", "{").
        return KeyboardShortcut(characters, modifiers: isLetter || isFunctionKey ? flags : flags.subtracting(.shift))
    }
}

/// The Shortcuts pane's model: lists the commands, records and checks new shortcuts, saves them.
@MainActor
@Observable
final class ShortcutsEditor {
    struct Row: Identifiable, Equatable {
        var id: String
        var title: String
        var shortcut: KeyboardShortcut?
        var isCustomized: Bool
        /// Only menu items answer to key equivalents.
        var isEditable: Bool
    }

    private(set) var rows: [Row] = []
    private(set) var recordingID: String?
    private(set) var message: String?
    private(set) var hasOverrides = false
    /// Shortcuts that more than one command uses, as text.
    private(set) var conflicts: [String] = []

    @ObservationIgnored private let commands: CommandRegistry
    @ObservationIgnored private let shortcuts: ShortcutRegistry
    @ObservationIgnored private let store: BrowserStore
    @ObservationIgnored private let recorder = ShortcutRecorder()
    /// The window to record in; replaced in tests, which have no key window.
    @ObservationIgnored var recordingWindow: @MainActor () -> NSWindow? = { (NSApp as NSApplication?)?.keyWindow }
    /// The latest save. Each one waits for the one before, so the last choice is what stays.
    @ObservationIgnored private(set) var saving: Task<Void, Never>?

    init(commands: CommandRegistry, shortcuts: ShortcutRegistry, store: BrowserStore) {
        self.commands = commands
        self.shortcuts = shortcuts
        self.store = store
    }

    func refresh() {
        rows = commands.commands
            .filter { $0.menu != nil || $0.shortcut != nil }
            .map { command in
                Row(id: command.id, title: command.title, shortcut: command.shortcut,
                    isCustomized: commands.isShortcutCustomized(command.id), isEditable: command.menu != nil)
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        hasOverrides = !commands.shortcutOverrides.isEmpty
        conflicts = shortcuts.conflicts.keys.map(\.description).sorted()
    }

    // MARK: Recording

    func startRecording(id: String) {
        message = nil
        recordingID = id
        recorder.start(window: recordingWindow(),
                       onKey: { [weak self] in self?.recorded($0, for: id) },
                       onCancel: { [weak self] in self?.stopRecording() },
                       onInvalid: { [weak self] in self?.message = "Shortcuts need ⌘ or ⌃." })
    }

    func stopRecording() {
        recorder.stop()
        recordingID = nil
        message = nil
    }

    private func recorded(_ shortcut: KeyboardShortcut, for id: String) {
        if let owner = shortcuts.owner(of: shortcut, excluding: id) {
            startRecording(id: id)
            message = ShortcutRegistry.standardShortcuts[shortcut] != nil
                ? "\(shortcut) is used by \(owner) and can't be reassigned."
                : "\(shortcut) is already used by \(owner)."
            return
        }
        change { $0.setShortcut(shortcut, for: id) }
    }

    // MARK: Other changes

    func clear(id: String) {
        change { $0.setShortcut(nil, for: id) }
    }

    func reset(id: String) {
        change { $0.resetShortcut(for: id) }
    }

    func restoreDefaults() {
        change { $0.resetAllShortcuts() }
    }

    private func change(_ edit: (CommandRegistry) -> Void) {
        stopRecording()
        edit(commands)
        save()
        refresh()
    }

    // MARK: Saving

    private func save() {
        let stored = commands.shortcutOverrides.mapValues { StoredShortcutOverride($0) }
        saving = Task { [store, saving] in
            await saving?.value
            try? await store.setSetting(StoredShortcutOverride.settingKey, to: stored)
        }
    }

    /// Applies the saved shortcuts; unreadable data leaves the defaults.
    func load() async {
        guard let stored = try? await store.setting(StoredShortcutOverride.settingKey,
                                                    as: [String: StoredShortcutOverride].self) else { return }
        commands.setShortcutOverrides(stored.filter(\.value.isValid).mapValues(\.shortcut))
        refresh()
    }
}

/// Settings › Shortcuts.
struct ShortcutsSettingsView: View {
    let editor: ShortcutsEditor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(editor.rows) {
                TableColumn("Command", value: \.title)
                TableColumn("Shortcut") { ShortcutButton(row: $0, editor: editor) }
                    .width(140)
                TableColumn("") { ShortcutRowActions(row: $0, editor: editor) }
                    .width(60)
            }
            if let message = editor.message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if !editor.conflicts.isEmpty {
                Label("\(editor.conflicts.count) shortcut conflict(s): \(editor.conflicts.joined(separator: ", "))",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Restore Defaults") { editor.restoreDefaults() }
                    .disabled(!editor.hasOverrides)
            }
        }
        .padding(20)
        .onAppear { editor.refresh() }
        .onDisappear { editor.stopRecording() }
    }
}

/// Shows a row's shortcut; a click records a new one.
private struct ShortcutButton: View {
    let row: ShortcutsEditor.Row
    let editor: ShortcutsEditor

    private var isRecording: Bool { editor.recordingID == row.id }

    var body: some View {
        Button {
            if isRecording { editor.stopRecording() } else { editor.startRecording(id: row.id) }
        } label: {
            label.frame(maxWidth: .infinity, alignment: .leading)
        }
        // A table's default button style has no bezel, so it wouldn't look clickable.
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!row.isEditable)
        .accessibilityLabel("Shortcut for \(row.title)")
        .accessibilityValue(isRecording ? "Type shortcut…" : row.shortcut?.description ?? "None")
    }

    @ViewBuilder private var label: some View {
        if isRecording {
            Text("Type shortcut…").foregroundStyle(Color.accentColor)
        } else if let shortcut = row.shortcut {
            Text(shortcut.description).font(.body.monospaced())
        } else {
            Text("None").foregroundStyle(.secondary)
        }
    }
}

/// Remove and reset, for the rows where they apply.
private struct ShortcutRowActions: View {
    let row: ShortcutsEditor.Row
    let editor: ShortcutsEditor

    var body: some View {
        HStack(spacing: 6) {
            if row.shortcut != nil, row.isEditable {
                action("Remove Shortcut", icon: "xmark.circle") { editor.clear(id: row.id) }
            }
            if row.isCustomized {
                action("Reset to Default", icon: "arrow.uturn.backward") { editor.reset(id: row.id) }
            }
        }
        .buttonStyle(.borderless)
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: icon) }
            .help(title)
            .accessibilityLabel(title)
    }
}
