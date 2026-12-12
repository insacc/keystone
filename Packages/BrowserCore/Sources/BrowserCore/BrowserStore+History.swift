import Foundation
import GRDB

// History: one row per (profile, URL) with a visit count, searched through FTS5.
public extension BrowserStore {
    /// Records a visit: inserts the URL or bumps its count, time and title.
    func recordVisit(profile: ProfileID, url: String, title: String, at date: Date? = nil) async throws {
        let visitedAt = date ?? currentDate
        try await write { db in
            if var entry = try HistoryEntry.filter(Column("profile_id") == profile && Column("url") == url).fetchOne(db) {
                entry.visitCount += 1
                entry.visitedAt = max(entry.visitedAt, visitedAt)
                if !title.isEmpty { entry.title = title }
                try entry.update(db)
            } else {
                var entry = HistoryEntry(profileID: profile, url: url, title: title, visitedAt: visitedAt)
                try entry.insert(db)
            }
        }
    }

    /// Imports history from another browser in one transaction. Merging is
    /// idempotent, so importing the same history twice changes nothing: a URL
    /// already known keeps the larger visit count and the later visit time, and
    /// gains a title if it had none. Returns how many URLs were new.
    @discardableResult
    func importHistory(_ entries: [HistoryEntry]) async throws -> Int {
        try await write { db in
            var added = 0
            for imported in entries {
                let match = Column("profile_id") == imported.profileID && Column("url") == imported.url
                if var entry = try HistoryEntry.filter(match).fetchOne(db) {
                    let merged = HistoryEntry(id: entry.id, profileID: entry.profileID, url: entry.url,
                                              title: entry.title.isEmpty ? imported.title : entry.title,
                                              visitedAt: max(entry.visitedAt, imported.visitedAt),
                                              visitCount: max(entry.visitCount, imported.visitCount))
                    guard merged != entry else { continue }
                    entry = merged
                    try entry.update(db)
                } else {
                    var entry = imported
                    entry.id = nil
                    try entry.insert(db)
                    added += 1
                }
            }
            return added
        }
    }

    /// Updates the title of a visited URL (titles arrive after the visit).
    func updateHistoryTitle(profile: ProfileID, url: String, title: String) async throws {
        try await write { db in
            _ = try HistoryEntry.filter(Column("profile_id") == profile && Column("url") == url)
                .updateAll(db, Column("title").set(to: title))
        }
    }

    func recentHistory(profile: ProfileID, limit: Int = 100) async throws -> [HistoryEntry] {
        try await read { db in
            try HistoryEntry.filter(Column("profile_id") == profile)
                .order(Column("visited_at").desc).limit(limit).fetchAll(db)
        }
    }

    /// Full-text search over titles and URLs, best match first.
    ///
    /// Every word matches as a prefix ("git hub" finds "GitHub Hub"). Ranking mixes
    /// text relevance (title weighted above URL), host-prefix matches, visit
    /// count and recency.
    func searchHistory(profile: ProfileID, query: String, limit: Int = 20) async throws -> [HistoryMatch] {
        let words = Self.searchWords(query)
        guard !words.isEmpty else { return [] }
        let pattern = words.map { "\"\($0)\"*" }.joined(separator: " ")
        let now = currentDate
        return try await read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT history.*, bm25(history_fts, 4.0, 1.0) AS relevance
                FROM history JOIN history_fts ON history_fts.rowid = history.id
                WHERE history_fts MATCH ? AND history.profile_id = ?
                ORDER BY relevance LIMIT 300
                """, arguments: [pattern, profile])
            let matches = try rows.map { row in
                let entry = try HistoryEntry(row: row)
                let relevance: Double = row["relevance"]
                return HistoryMatch(entry: entry, score: Self.score(entry, relevance: relevance, words: words, now: now))
            }
            return Array(matches.sorted { $0.score > $1.score }.prefix(limit))
        }
    }

    func deleteHistory(profile: ProfileID, url: String) async throws {
        try await write { db in
            _ = try HistoryEntry.filter(Column("profile_id") == profile && Column("url") == url).deleteAll(db)
        }
    }

    /// Deletes a profile's history, all of it or only visits since `date`.
    func clearHistory(profile: ProfileID, since date: Date? = nil) async throws {
        try await write { db in
            var request = HistoryEntry.filter(Column("profile_id") == profile)
            if let date { request = request.filter(Column("visited_at") >= date) }
            _ = try request.deleteAll(db)
        }
    }

    nonisolated internal static func searchWords(_ query: String) -> [String] {
        query.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    nonisolated internal static func score(_ entry: HistoryEntry, relevance: Double, words: [String], now: Date) -> Double {
        // bm25 is negative; more negative is more relevant.
        var score = -relevance
        if let first = words.first, let host = URL(string: entry.url)?.host()?.lowercased() {
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            if bare.hasPrefix(first) { score += 3 }
        }
        score += log(1 + Double(entry.visitCount))
        let days = max(0, now.timeIntervalSince(entry.visitedAt) / 86_400)
        score += 2 / (1 + days / 7)
        return score
    }
}
