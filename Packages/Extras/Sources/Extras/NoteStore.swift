import AppKit
import BrowserCore
import Foundation

/// A note's body, stored as the payload of its sidebar item (kind `.note`):
/// rich text as RTF, plus plain text for search.
struct NoteContent: Codable, Equatable, Sendable {
    /// RTF, base64 (JSON has no bytes).
    var rtf: String
    var text: String

    static let empty = NoteContent(rtf: "", text: "")

    init(rtf: String, text: String) {
        self.rtf = rtf
        self.text = text
    }

    @MainActor
    init(_ attributed: NSAttributedString) {
        let range = NSRange(location: 0, length: attributed.length)
        let data = (try? attributed.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]))
            ?? Data()
        self.init(rtf: data.base64EncodedString(), text: attributed.string)
    }

    @MainActor
    var attributed: NSAttributedString {
        guard let data = Data(base64Encoded: rtf), !data.isEmpty,
              let string = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                                   documentAttributes: nil) else {
            return NSAttributedString(string: text)
        }
        return string
    }

    static func decode(_ payload: JSONText?) -> NoteContent {
        guard let data = payload?.rawValue.data(using: .utf8),
              let content = try? JSONDecoder().decode(NoteContent.self, from: data) else { return .empty }
        return content
    }

    var payload: JSONText? { try? JSONText(self) }

    /// The sidebar title: the first non-empty line, shortened.
    var title: String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.count > 60 ? String(line.prefix(59)) + "…" : line
    }

    /// A one-line excerpt after the title, for search results.
    var excerpt: String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.dropFirst().joined(separator: " ").prefix(120).description
    }
}

/// Creating, reading and saving notes.
@MainActor
struct NoteStore {
    let store: BrowserStore

    func create(in space: SpaceID, section: SidebarItem.Section = .today,
                placement: Placement<SidebarItemID> = .top) async throws -> SidebarItem {
        try await store.insertItem(SidebarItem(spaceID: space, kind: .note, section: section, sortKey: "",
                                               createdAt: Date(), payload: NoteContent.empty.payload),
                                   placement: placement)
    }

    func content(of id: SidebarItemID) async -> NoteContent {
        NoteContent.decode(try? await store.item(id)?.payload)
    }

    /// Saves the body and keeps the sidebar title in step with its first line.
    func save(_ content: NoteContent, to id: SidebarItemID) async {
        let payload = content.payload
        let title = content.title
        try? await store.updateItem(id) { item in
            item.payload = payload
            item.title = title
        }
    }

    /// Every note in every space (for the command bar).
    func allNotes() async -> [SidebarItem] {
        let spaces = (try? await store.spaces()) ?? []
        var notes: [SidebarItem] = []
        for space in spaces {
            notes += ((try? await store.items(in: space.id)) ?? []).filter { $0.kind == .note }
        }
        return notes
    }
}
