import AppShell
import BrowserCore
import Foundation
import Observation

/// A note as lists show it (the command bar and the Library).
struct NoteSummary: Identifiable, Equatable {
    static let untitled = "Untitled Note"

    let id: SidebarItemID
    let title: String
    /// The line after the title, then the space.
    let subtitle: String
    /// The whole body, for searching.
    let text: String
    let date: Date

    init(note: SidebarItem, title: String, content: NoteContent, spaceName: String?) {
        id = note.id
        self.title = note.titleOverride ?? (title.isEmpty ? Self.untitled : title)
        subtitle = [content.excerpt.isEmpty ? "Note" : content.excerpt, spaceName].compactMap { $0 }.joined(separator: " · ")
        text = content.text
        date = note.lastActiveAt ?? note.createdAt
    }
}

/// The Library's Notes: every space's notes, newest first, filtered by a search.
@MainActor
@Observable
final class NotesLibraryModel {
    var query = ""
    private var notes: [NoteSummary] = []
    @ObservationIgnored private weak var components: NotesComponents?
    @ObservationIgnored private weak var library: LibraryRegistry?

    init(components: NotesComponents, library: LibraryRegistry) {
        self.components = components
        self.library = library
    }

    /// The notes matching every word of the search, in the title or the text.
    var rows: [NoteSummary] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return notes }
        return notes.filter { note in
            let haystack = "\(note.title)\n\(note.text)".lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    func load() async {
        guard let components else { return }
        notes = await components.summaries().sorted { $0.date > $1.date }
    }

    func open(_ note: NoteSummary) async {
        await components?.tabs.activate(note.id)
        // The note may have been active already; the Library closes either way.
        library?.close()
    }

    func delete(_ note: NoteSummary) async {
        guard let components, components.confirm(note.title) else { return }
        await components.delete(note.id)
        await load()
    }

    /// The new note becomes active, which closes the Library.
    func create() async {
        await components?.newNote()
    }
}
