import AppKit
import AppShell
import BrowserCore
import EngineKit
@testable import Extras
import Foundation
import Testing

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
private struct Harness {
    let store: BrowserStore
    let tabs: TabManager
    let registry = FeatureRegistry()
    let notes: NotesComponents

    init(store: BrowserStore? = nil) async throws {
        self.store = try store ?? BrowserStore.inMemory()
        tabs = TabManager(store: self.store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-notes"))
        notes = NotesComponents(tabs: tabs)
        notes.install(in: registry)
        await tabs.start()
    }
}

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(ExtrasFeature())
    #expect(registry.installedFeatureIDs == [ExtrasFeature.id])
}

@MainActor
@Test func noteContentKeepsRichTextAndATitle() {
    let text = NSMutableAttributedString(string: "  \nGroceries list\nmilk\neggs",
                                         attributes: [.font: NSFont.systemFont(ofSize: 15)])
    text.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 15), range: NSRange(location: 3, length: 9))
    let content = NoteContent(text)
    #expect(content.title == "Groceries list")
    #expect(content.excerpt == "milk eggs")
    let decoded = NoteContent.decode(content.payload)
    #expect(decoded == content)
    let font = decoded.attributed.attribute(.font, at: 4, effectiveRange: nil) as? NSFont
    #expect(font.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true, "bold survives")
    #expect(NoteContent(NSAttributedString(string: String(repeating: "a", count: 80))).title.count == 60)
    #expect(NoteContent.decode(nil) == .empty)
}

/// A new note starts on a large title line; Return continues in body text.
@MainActor
@Test func newNoteStartsWithATitleLine() {
    let editor = NoteEditorView(noteID: SidebarItemID(), content: .empty) { _ in }
    let text = editor.textView
    #expect(text is NoteTextView)
    #expect((text.typingAttributes[.font] as? NSFont)?.pointSize == NoteTextView.titleFont.pointSize)
    text.insertText("Groceries", replacementRange: text.selectedRange())
    #expect(editor.textView(text, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect((text.typingAttributes[.font] as? NSFont)?.pointSize == NoteTextView.bodyFont.pointSize)
    text.insertText("milk", replacementRange: text.selectedRange())
    #expect(NoteContent(text.textStorage ?? NSTextStorage()).title == "Groceries")
    // A note that already has text opens in body text.
    let existing = NoteEditorView(noteID: SidebarItemID(), content: NoteContent(NSAttributedString(string: "x"))) { _ in }
    #expect((existing.textView.typingAttributes[.font] as? NSFont)?.pointSize == NoteTextView.bodyFont.pointSize)
}

/// Acceptance: create a note, type formatted text, restart, still there;
/// find it from the command bar; pin it and put it in a folder.
@MainActor
@Test func notesPersistSearchAndBehaveLikeTabs() async throws {
    let store = try BrowserStore.inMemory()
    var harness = try await Harness(store: store)
    #expect(harness.registry.commands.command("note.new")?.shortcut == KeyboardShortcut("n", modifiers: [.command, .control]))
    #expect(harness.registry.shortcuts.conflicts.isEmpty)

    let id = try #require(await harness.notes.newNote())
    #expect(harness.tabs.activeItemID == id)
    #expect(harness.tabs.activeTab == nil)
    let editor = try #require(harness.registry.pageContent?(id) as? NoteEditorView)
    #expect(harness.registry.pageContent?(id) === editor, "the same editor comes back")

    // Type, then make a body word bold (the title line already is).
    editor.textView.insertText("Launch plan", replacementRange: NSRange(location: 0, length: 0))
    _ = editor.textView(editor.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    editor.textView.insertText("Ship Phase 18 notes", replacementRange: editor.textView.selectedRange())
    editor.textView.setSelectedRange(NSRange(location: 12, length: 4))
    editor.toggleTrait(.boldFontMask)
    editor.flush()
    await waitFor { harness.tabs.item(id)?.title == "Launch plan" }
    #expect(harness.tabs.item(id)?.title == "Launch plan", "the sidebar title follows the first line")

    // Restart: a new TabManager and feature on the same store.
    harness.tabs.stop()
    harness = try await Harness(store: store)
    await waitFor { harness.tabs.item(id) != nil }
    await harness.tabs.activate(id)
    let reopened = try #require(harness.registry.pageContent?(id) as? NoteEditorView)
    #expect(reopened.textView.string == "Launch plan\nShip Phase 18 notes")
    let font = reopened.textView.textStorage?.attribute(.font, at: 13, effectiveRange: nil) as? NSFont
    #expect(font.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true)

    // The command bar finds it by its text.
    let provider = try #require(harness.registry.commandBarProviders.providers.first { $0.id == "notes" })
    let items = await provider.load()
    let hit = try #require(items.first { $0.id == id.rawValue })
    #expect(hit.title == "Launch plan")
    #expect(hit.url?.contains("Phase 18") == true, "the body is searchable")
    await harness.tabs.activate(try #require(await harness.tabs.openTab(URL(string: "https://a.example")!)))
    hit.action()
    await waitFor { harness.tabs.activeItemID == id }
    #expect(harness.tabs.activeItemID == id)

    // Pin it, then fold it into a folder in Pinned.
    try await store.pin(id)
    let space = try #require(harness.tabs.activeSpaceID)
    let folder = try await store.insertItem(SidebarItem(spaceID: space, kind: .folder, section: .pinned, title: "Plans",
                                                        sortKey: ""), placement: .top)
    try await store.moveItem(id, to: space, section: .pinned, parent: folder.id, placement: .bottom)
    await waitFor { harness.tabs.item(id)?.parentID == folder.id }
    #expect(harness.tabs.item(id)?.section == .pinned)
    #expect(harness.tabs.item(id)?.parentID == folder.id)
    #expect(try await store.item(id)?.payload != nil, "moving keeps the text")

    // Delete (confirmed).
    #expect(harness.registry.sidebarItemMenu.items(for: try #require(harness.tabs.item(id))).map(\.title) == ["Delete Note…"])
    await harness.notes.delete(id)
    #expect(try await store.item(id) == nil)
    harness.tabs.stop()
}

@MainActor
@Test func notesLeaveOtherPageContentAlone() async throws {
    let registry = FeatureRegistry()
    let other = NSView()
    registry.pageContent = { _ in other }  // e.g. Split View, installed earlier
    let store = try BrowserStore.inMemory()
    let tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-notes2"))
    NotesComponents(tabs: tabs).install(in: registry)
    await tabs.start()
    let tab = try #require(await tabs.openTab(URL(string: "https://a.example")!))
    #expect(registry.pageContent?(tab) === other)
    tabs.stop()
}
