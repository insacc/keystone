import DesignSystem
import SwiftUI

enum NotesLibraryText {
    static let title = "Notes"
    static let searchPrompt = "Search notes"
    static let create = "New Note"
    static let delete = "Delete Note…"
    static let emptyTitle = "No Notes"
    static let emptyDetail = "Notes from every space appear here."
    static let noMatchesTitle = "No Matches"
    static let noMatchesDetail = "No note contains these words."
}

/// The Library's Notes: search, open, create and delete.
struct NotesLibraryView: View {
    @Bindable var model: NotesLibraryModel

    var body: some View {
        let rows = model.rows
        LibraryPane(title: NotesLibraryText.title, searchPrompt: NotesLibraryText.searchPrompt, query: $model.query) {
            ChromeIconButton("plus", label: NotesLibraryText.create) { Task { await model.create() } }
        } content: {
            if rows.isEmpty {
                emptyState
            } else {
                ForEach(rows) { row($0) }
            }
        }
        .task { await model.load() }
    }

    private var emptyState: LibraryEmptyState {
        model.query.isEmpty
            ? LibraryEmptyState(icon: "note.text", title: NotesLibraryText.emptyTitle, detail: NotesLibraryText.emptyDetail)
            : LibraryEmptyState(icon: "magnifyingglass", title: NotesLibraryText.noMatchesTitle,
                                detail: NotesLibraryText.noMatchesDetail)
    }

    private func row(_ note: NoteSummary) -> some View {
        LibraryRow(title: note.title, subtitle: note.subtitle, action: { Task { await model.open(note) } }, icon: {
            Image(systemName: "note.text").foregroundStyle(.secondary)
        })
        .contextMenu {
            Button(NotesLibraryText.delete) { Task { await model.delete(note) } }
        }
    }
}
