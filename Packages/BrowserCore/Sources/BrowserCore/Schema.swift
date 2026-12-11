import GRDB

/// Numbered migrations. Never edit a shipped migration: add the next one.
enum Schema {
    static let migrationNames = ["v1-initial"]

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration(migrationNames[0], migrate: createInitialSchema)
        return migrator
    }

    // swiftlint:disable:next function_body_length
    private static func createInitialSchema(_ db: Database) throws {
        try db.create(table: "profiles") { table in
            table.primaryKey("id", .text)
            table.column("name", .text).notNull()
            table.column("storage_dir", .text).notNull().unique()
        }
        try db.create(table: "spaces") { table in
            table.primaryKey("id", .text)
            table.column("name", .text).notNull()
            table.column("icon", .text)
            table.column("theme", .text)
            table.column("profile_id", .text).notNull().indexed()
                .references("profiles", onDelete: .restrict)
            table.column("sort_key", .text).notNull()
            table.column("archive_after_hours", .integer)
        }
        try db.create(table: "sidebar_items") { table in
            table.primaryKey("id", .text)
            table.column("space_id", .text).notNull().references("spaces", onDelete: .cascade)
            table.column("parent_id", .text).references("sidebar_items", onDelete: .cascade)
            table.column("kind", .text).notNull()
            table.column("section", .text).notNull()
            table.column("title_override", .text)
            table.column("pinned_url", .text)
            table.column("current_url", .text)
            table.column("title", .text).notNull().defaults(to: "")
            table.column("favicon_url", .text)
            table.column("sort_key", .text).notNull()
            table.column("last_active_at", .datetime)
            table.column("created_at", .datetime).notNull()
            table.column("payload", .text)
        }
        try db.create(index: "sidebar_items_order", on: "sidebar_items",
                      columns: ["space_id", "section", "parent_id", "sort_key"])
        try db.create(index: "sidebar_items_parent", on: "sidebar_items", columns: ["parent_id"])

        try db.create(table: "favorites") { table in
            table.primaryKey("id", .text)
            table.column("url", .text).notNull()
            table.column("title", .text).notNull()
            table.column("favicon_url", .text)
            table.column("sort_key", .text).notNull()
        }

        try db.create(table: "history") { table in
            table.autoIncrementedPrimaryKey("id")
            table.column("profile_id", .text).notNull().references("profiles", onDelete: .cascade)
            table.column("url", .text).notNull()
            table.column("title", .text).notNull().defaults(to: "")
            table.column("visited_at", .datetime).notNull()
            table.column("visit_count", .integer).notNull().defaults(to: 1)
            table.uniqueKey(["profile_id", "url"])
        }
        try db.create(index: "history_recent", on: "history", columns: ["profile_id", "visited_at"])
        try db.create(virtualTable: "history_fts", using: FTS5()) { fts in
            fts.synchronize(withTable: "history")
            fts.tokenizer = .unicode61()
            fts.column("title")
            fts.column("url")
        }

        try db.create(table: "archive") { table in
            table.primaryKey("id", .text)
            table.column("space_id", .text).notNull().indexed().references("spaces", onDelete: .cascade)
            table.column("url", .text).notNull()
            table.column("title", .text).notNull()
            table.column("favicon_url", .text)
            table.column("archived_at", .datetime).notNull()
            table.column("reason", .text).notNull()
        }

        try db.create(table: "routing_rules") { table in
            table.primaryKey("id", .text)
            table.column("sort_key", .text).notNull()
            table.column("payload", .text).notNull()
        }
        try db.create(table: "settings") { table in
            table.primaryKey("key", .text)
            table.column("value", .text).notNull()
        }
        try db.create(table: "window_state") { table in
            table.primaryKey("id", .integer).check { $0 == 1 }
            table.column("value", .text).notNull()
        }
    }
}
