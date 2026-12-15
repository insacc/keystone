import AppKit
import AppShell
import BrowserCore

/// Extras: notes in the sidebar (Phase 18A), and the bug report and feedback
/// form (prefilled GitHub issues in builds without a destination). Sync (18B)
/// is not built yet.
@MainActor
public struct ExtrasFeature: KeystoneFeature {
    public static let id = "extras"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        NotesComponents(tabs: shell.tabManager).install(in: registry)
        Feedback.register(in: registry, tabs: shell.tabManager)
    }
}

/// Notes: sidebar items of kind `.note` shown as a rich-text editor in the
/// page area. Kept alive by the closures it installs.
@MainActor
final class NotesComponents {
    let tabs: TabManager
    let notes: NoteStore
    /// One editor per note opened this session (keeps undo and scroll position).
    private(set) var editors: [SidebarItemID: NoteEditorView] = [:]

    init(tabs: TabManager) {
        self.tabs = tabs
        notes = NoteStore(store: tabs.store)
    }

    func install(in registry: FeatureRegistry) {
        registry.keepAlive(self)
        // Chain with other page-content providers (Split View): notes first, then theirs.
        let previous = registry.pageContent
        registry.pageContent = { [self] id in editor(for: id) ?? previous?(id) }
        registry.commands.register(Command(id: "note.new", title: "New Note", keywords: ["note", "write", "text"],
                                           shortcut: KeyboardShortcut("n", modifiers: [.command, .control]),
                                           menu: .file, menuGroup: 0) { [weak self] in
            Task { await self?.newNote() }
        })
        registerFormatting(in: registry)
        let search: @MainActor () async -> [CommandBarItem] = { [weak self] in await self?.searchItems() ?? [] }
        registry.commandBarProviders.register(CommandBarProvider(id: "notes", title: "Notes", order: 20, limit: 5,
                                                                 load: search))
        registry.sidebarItemMenu.register("notes") { [weak self] item in
            guard item.kind == .note else { return [] }
            return [SidebarItemMenuItem(title: "Delete Note…") { self?.confirmDelete(item) }]
        }
    }

    var activeEditor: NoteEditorView? { tabs.activeItemID.flatMap { editors[$0] } }

    /// Format menu: ⌘B, ⌘I, ⌘U while a note is being edited.
    private func registerFormatting(in registry: FeatureRegistry) {
        let format = MenuLocation.custom("Format")
        let enabled: @MainActor () -> Bool = { [weak self] in self?.activeEditor?.isEditing == true }
        registry.commands.register(Command(id: "note.bold", title: "Bold", keywords: ["note", "format"],
                                           shortcut: KeyboardShortcut("b"), menu: format, isEnabled: enabled,
                                           action: { [weak self] in self?.activeEditor?.toggleTrait(.boldFontMask) }))
        registry.commands.register(Command(id: "note.italic", title: "Italic", keywords: ["note", "format"],
                                           shortcut: KeyboardShortcut("i"), menu: format, isEnabled: enabled,
                                           action: { [weak self] in self?.activeEditor?.toggleTrait(.italicFontMask) }))
        registry.commands.register(Command(id: "note.underline", title: "Underline", keywords: ["note", "format"],
                                           shortcut: KeyboardShortcut("u"), menu: format, isEnabled: enabled,
                                           action: { [weak self] in self?.activeEditor?.toggleUnderline() }))
    }

    // MARK: Page

    func editor(for id: SidebarItemID) -> NSView? {
        if let editor = editors[id] { return editor }
        guard let item = tabs.item(id), item.kind == .note else { return nil }
        let notes = notes
        let editor = NoteEditorView(noteID: id, content: NoteContent.decode(item.payload)) { content in
            Task { await notes.save(content, to: id) }
        }
        editors[id] = editor
        return editor
    }

    // MARK: Actions

    @discardableResult
    func newNote() async -> SidebarItemID? {
        guard let space = tabs.activeSpaceID, let note = try? await notes.create(in: space) else { return nil }
        for _ in 0..<50 where tabs.item(note.id) == nil { try? await Task.sleep(for: .milliseconds(10)) }
        await tabs.activate(note.id)
        return note.id
    }

    func delete(_ id: SidebarItemID) async {
        editors.removeValue(forKey: id)
        if tabs.activeItemID == id { await tabs.close(id) }
        try? await tabs.store.deleteItem(id)
    }

    /// Overridable in tests (no alert there).
    var confirm: @MainActor (String) -> Bool = { title in
        let alert = NSAlert()
        alert.messageText = "Delete \u{201C}\(title)\u{201D}?"
        alert.informativeText = "The note cannot be recovered."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func confirmDelete(_ item: SidebarItem) {
        guard confirm(item.title.isEmpty ? "Untitled Note" : item.title) else { return }
        Task { await delete(item.id) }
    }

    // MARK: Command bar

    /// Every note, matched on its title and its text.
    func searchItems() async -> [CommandBarItem] {
        editors.values.forEach { $0.flush() }  // search what is on screen, not the last save
        let spaces = Dictionary(uniqueKeysWithValues: tabs.spaces.map { ($0.id, $0.name) })
        return await notes.allNotes().map { note in
            let content = NoteContent.decode(note.payload)
            let title = note.titleOverride ?? (note.title.isEmpty ? "Untitled Note" : note.title)
            let place = spaces[note.spaceID].map { " · \($0)" } ?? ""
            let tabs = tabs
            // The body goes in `url` so the command bar matches it; the subtitle is what shows.
            return CommandBarItem(id: note.id.rawValue, title: title,
                                  subtitle: (content.excerpt.isEmpty ? "Note" : content.excerpt) + place,
                                  icon: "note.text", url: content.text, date: note.lastActiveAt ?? note.createdAt) {
                Task { await tabs.activate(note.id) }
            }
        }
    }
}
