import Foundation

/// Firefox-family profiles (Zen): bookmarks and history live in `places.sqlite`.
enum FirefoxPlacesReader {
    /// The toolbar's contents at the top level, then the other roots as folders
    /// when they hold anything.
    static func bookmarks(databaseAt url: URL) throws -> [ImportedNode] {
        struct Row {
            let id: Int64, parent: Int64, position: Int64, isFolder: Bool
            let title: String, url: String?
        }
        let snapshot = try SQLiteSnapshot(copying: url)
        var rows: [Row] = []
        var roots: [String: Int64] = [:]
        try snapshot.forEachRow("""
            SELECT b.id, b.parent, b.position, b.type, b.title, p.url, p.title, b.guid
            FROM moz_bookmarks b LEFT JOIN moz_places p ON p.id = b.fk WHERE b.type IN (1, 2)
            """) { row in
            let isFolder = row.int64(3) == 2
            let title = row.text(4).flatMap { $0.isEmpty ? nil : $0 } ?? row.text(6) ?? ""
            rows.append(Row(id: row.int64(0), parent: row.int64(1), position: row.int64(2), isFolder: isFolder,
                            title: title, url: isFolder ? nil : row.text(5)))
            if let guid = row.text(7) { roots[guid] = row.int64(0) }
        }
        let byParent = Dictionary(grouping: rows, by: \.parent).mapValues { $0.sorted { $0.position < $1.position } }
        func nodes(in parent: Int64) -> [ImportedNode] {
            (byParent[parent] ?? []).compactMap { row in
                if row.isFolder { return .folder(title: row.title.isEmpty ? "Folder" : row.title, children: nodes(in: row.id)) }
                guard let url = row.url, ImportedLink.isImportable(url) else { return nil }
                return .link(ImportedLink(url: url, title: row.title))
            }
        }
        var result = roots["toolbar_____"].map(nodes(in:)) ?? []
        let otherRoots = [
            ("menu________", "Bookmarks Menu"),
            ("unfiled_____", "Other Bookmarks"),
            ("mobile______", "Mobile Bookmarks"),
        ]
        for (guid, title) in otherRoots {
            let inner = roots[guid].map(nodes(in:)) ?? []
            if !inner.isEmpty { result.append(.folder(title: title, children: inner)) }
        }
        return result
    }

    /// The most recently visited pages, newest first.
    static func history(databaseAt url: URL, limit: Int) throws -> [ImportedVisit] {
        let snapshot = try SQLiteSnapshot(copying: url)
        var visits: [ImportedVisit] = []
        try snapshot.forEachRow("""
            SELECT url, title, visit_count, last_visit_date FROM moz_places
            WHERE visit_count > 0 AND hidden = 0 AND last_visit_date IS NOT NULL
            ORDER BY last_visit_date DESC LIMIT \(limit)
            """) { row in
            guard let url = row.text(0), ImportedLink.isImportable(url) else { return }
            visits.append(ImportedVisit(url: url, title: row.text(1) ?? "",
                                        visitedAt: Date(timeIntervalSince1970: Double(row.int64(3)) / 1_000_000),
                                        visitCount: Int(row.int64(2))))
        }
        return visits
    }
}
