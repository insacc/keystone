import Foundation
import GRDB

// Favorites (shared across spaces), routing rules, settings and window state.
public extension BrowserStore {
    func favorites() async throws -> [Favorite] {
        try await read { db in try Favorite.order(Column("sort_key")).fetchAll(db) }
    }

    func observeFavorites() -> AsyncThrowingStream<[Favorite], any Error> {
        observe { db in try Favorite.order(Column("sort_key")).fetchAll(db) }
    }

    @discardableResult
    func addFavorite(url: String, title: String, faviconURL: String? = nil,
                     placement: Placement<FavoriteID> = .bottom) async throws -> Favorite {
        try await write { db in
            let siblings = try Favorite.order(Column("sort_key")).fetchAll(db).map { ($0.id, $0.sortKey) }
            let favorite = Favorite(url: url, title: title, faviconURL: faviconURL,
                                    sortKey: try Ordering.key(for: placement, in: siblings))
            try favorite.insert(db)
            return favorite
        }
    }

    func updateFavorite(_ id: FavoriteID, url: String? = nil, title: String? = nil, faviconURL: String? = nil) async throws {
        try await write { db in
            guard var favorite = try Favorite.fetchOne(db, key: id) else { throw BrowserStoreError.notFound("\(id)") }
            favorite.url = url ?? favorite.url
            favorite.title = title ?? favorite.title
            favorite.faviconURL = faviconURL ?? favorite.faviconURL
            try favorite.update(db)
        }
    }

    func moveFavorite(_ id: FavoriteID, to placement: Placement<FavoriteID>) async throws {
        try await write { db in
            guard var favorite = try Favorite.fetchOne(db, key: id) else { throw BrowserStoreError.notFound("\(id)") }
            let siblings = try Favorite.filter(Column("id") != id).order(Column("sort_key")).fetchAll(db)
                .map { ($0.id, $0.sortKey) }
            favorite.sortKey = try Ordering.key(for: placement, in: siblings)
            try favorite.update(db)
        }
    }

    func removeFavorite(_ id: FavoriteID) async throws {
        try await write { db in _ = try Favorite.deleteOne(db, key: id) }
    }

    // MARK: Routing rules (payload owned by the Routing feature)

    func routingRules() async throws -> [RoutingRule] {
        try await read { db in try RoutingRule.order(Column("sort_key")).fetchAll(db) }
    }

    func observeRoutingRules() -> AsyncThrowingStream<[RoutingRule], any Error> {
        observe { db in try RoutingRule.order(Column("sort_key")).fetchAll(db) }
    }

    /// Adds a rule at the end of the list.
    @discardableResult
    func addRoutingRule(_ payload: JSONText) async throws -> RoutingRule {
        try await write { db in
            let last = try RoutingRule.order(Column("sort_key").desc).fetchOne(db)?.sortKey
            let rule = RoutingRule(sortKey: SortKey.between(last, nil), payload: payload)
            try rule.insert(db)
            return rule
        }
    }

    func updateRoutingRule(_ id: RoutingRuleID, payload: JSONText) async throws {
        try await write { db in
            let changed = try RoutingRule.filter(key: id).updateAll(db, Column("payload").set(to: payload))
            if changed == 0 { throw BrowserStoreError.notFound("\(id)") }
        }
    }

    func moveRoutingRule(_ id: RoutingRuleID, to placement: Placement<RoutingRuleID>) async throws {
        try await write { db in
            guard var rule = try RoutingRule.fetchOne(db, key: id) else { throw BrowserStoreError.notFound("\(id)") }
            let siblings = try RoutingRule.filter(Column("id") != id).order(Column("sort_key")).fetchAll(db)
                .map { ($0.id, $0.sortKey) }
            rule.sortKey = try Ordering.key(for: placement, in: siblings)
            try rule.update(db)
        }
    }

    func deleteRoutingRule(_ id: RoutingRuleID) async throws {
        try await write { db in _ = try RoutingRule.deleteOne(db, key: id) }
    }

    // MARK: Settings (key → JSON; each module owns its keys)

    func setting<Value: Decodable & Sendable>(_ key: String, as type: Value.Type = Value.self) async throws -> Value? {
        try await rawSetting(key)?.decode(type)
    }

    func rawSetting(_ key: String) async throws -> JSONText? {
        try await read { db in try JSONText.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key]) }
    }

    func setSetting<Value: Encodable>(_ key: String, to value: Value) async throws {
        let json = try JSONText(value)
        try await write { db in
            try db.execute(sql: "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           arguments: [key, json])
        }
    }

    func removeSetting(_ key: String) async throws {
        try await write { db in try db.execute(sql: "DELETE FROM settings WHERE key = ?", arguments: [key]) }
    }

    /// Copies every setting of another store into this one.
    func copySettings(from other: BrowserStore) async throws {
        let settings = try await other.read { db in
            try Row.fetchAll(db, sql: "SELECT key, value FROM settings").map { row -> (key: String, value: JSONText) in
                (row["key"], row["value"])
            }
        }
        try await write { db in
            for setting in settings {
                try db.execute(sql: "INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)",
                               arguments: [setting.key, setting.value])
            }
        }
    }

    func observeSetting(_ key: String) -> AsyncThrowingStream<JSONText?, any Error> {
        observe { db in try JSONText.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key]) }
    }

    // MARK: Window state

    /// Saved window state, or defaults on first run.
    func windowState() async throws -> WindowState {
        let json = try await read { db in
            try JSONText.fetchOne(db, sql: "SELECT value FROM window_state WHERE id = 1")
        }
        return try json?.decode(WindowState.self) ?? WindowState()
    }

    func saveWindowState(_ state: WindowState) async throws {
        let json = try JSONText(state)
        try await write { db in
            try db.execute(sql: "INSERT INTO window_state (id, value) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET value = excluded.value",
                           arguments: [json])
        }
    }
}
