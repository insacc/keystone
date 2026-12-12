import Foundation

/// Chromium profile files (Chrome, and Arc's "User Data" profiles): the
/// `Bookmarks` JSON file and the `History` SQLite database.
enum ChromiumReader {
    /// Seconds between Chromium's epoch (1601-01-01) and 1970-01-01.
    static let epochOffset: Double = 11_644_473_600

    static func date(chromiumMicroseconds value: Int64) -> Date {
        Date(timeIntervalSince1970: Double(value) / 1_000_000 - epochOffset)
    }

    /// The bookmarks bar's contents at the top level, then "Other Bookmarks"
    /// and "Mobile Bookmarks" as folders when they hold anything.
    static func bookmarks(from data: Data) throws -> [ImportedNode] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any] else { return [] }
        var nodes = children(of: roots["bookmark_bar"])
        for (key, title) in [("other", "Other Bookmarks"), ("synced", "Mobile Bookmarks")] {
            let inner = children(of: roots[key])
            if !inner.isEmpty { nodes.append(.folder(title: title, children: inner)) }
        }
        return nodes
    }

    private static func children(of value: Any?) -> [ImportedNode] {
        guard let folder = value as? [String: Any], let children = folder["children"] as? [[String: Any]] else { return [] }
        return children.compactMap { child in
            switch child["type"] as? String {
            case "url":
                guard let url = child["url"] as? String, ImportedLink.isImportable(url) else { return nil }
                return .link(ImportedLink(url: url, title: child["name"] as? String ?? ""))
            case "folder":
                return .folder(title: child["name"] as? String ?? "Folder", children: Self.children(of: child))
            default:
                return nil
            }
        }
    }

    /// The most recently visited pages, newest first.
    static func history(databaseAt url: URL, limit: Int) throws -> [ImportedVisit] {
        let snapshot = try SQLiteSnapshot(copying: url)
        var visits: [ImportedVisit] = []
        try snapshot.forEachRow("""
            SELECT url, title, visit_count, last_visit_time FROM urls
            WHERE hidden = 0 AND last_visit_time > 0 ORDER BY last_visit_time DESC LIMIT \(limit)
            """) { row in
            guard let url = row.text(0), ImportedLink.isImportable(url) else { return }
            visits.append(ImportedVisit(url: url, title: row.text(1) ?? "",
                                        visitedAt: date(chromiumMicroseconds: row.int64(3)),
                                        visitCount: Int(row.int64(2))))
        }
        return visits
    }
}
