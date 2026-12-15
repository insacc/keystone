import Foundation
import GRDB

// Archiving: tabs leave the sidebar but stay findable and restorable.
public extension BrowserStore {
    /// Moves a tab (or every tab inside a folder) to the archive and removes it
    /// from the sidebar. Returns the new archive entries.
    @discardableResult
    func archive(_ id: SidebarItemID, reason: ArchiveEntry.Reason) async throws -> [ArchiveEntry] {
        let now = currentDate
        return try await write { db in
            guard let item = try SidebarItem.fetchOne(db, key: id) else { throw BrowserStoreError.notFound("\(id)") }
            let entries = try Self.archiveTabs([item] + Self.descendants(db, of: id), at: now, reason: reason, db)
            _ = try SidebarItem.deleteOne(db, key: id)
            return entries
        }
    }

    /// Today tabs idle for longer than their space's `archiveAfterHours`.
    func staleTabs(at date: Date? = nil) async throws -> [SidebarItem] {
        let now = date ?? currentDate
        return try await read { db in try Self.fetchStaleTabs(db, now: now) }
    }

    /// Archives every stale Today tab (reason `.auto`). Returns what was archived.
    @discardableResult
    func archiveStaleTabs(at date: Date? = nil, keeping keep: Set<SidebarItemID> = []) async throws -> [ArchiveEntry] {
        let now = date ?? currentDate
        await flush()  // last-active times must be current
        return try await write { db in
            let stale = try Self.fetchStaleTabs(db, now: now).filter { !keep.contains($0.id) }
            let entries = try Self.archiveTabs(stale, at: now, reason: .auto, db)
            for item in stale { _ = try SidebarItem.deleteOne(db, key: item.id) }
            return entries
        }
    }

    /// Newest first; `space` nil lists every space.
    func archiveEntries(in space: SpaceID? = nil, limit: Int = 500) async throws -> [ArchiveEntry] {
        try await read { db in try Self.archiveRequest(space).limit(limit).fetchAll(db) }
    }

    func observeArchive(in space: SpaceID? = nil, limit: Int = 500) -> AsyncThrowingStream<[ArchiveEntry], any Error> {
        observe { db in try Self.archiveRequest(space).limit(limit).fetchAll(db) }
    }

    /// Puts an archived tab back at the top of its space's Today section.
    @discardableResult
    func restore(_ id: ArchiveEntryID, placement: Placement<SidebarItemID> = .top) async throws -> SidebarItem {
        guard let entry = try await read({ db in try ArchiveEntry.fetchOne(db, key: id) }) else {
            throw BrowserStoreError.notFound("\(id)")
        }
        let item = try await createTab(in: entry.spaceID, url: entry.url, title: entry.title, placement: placement)
        try await write { db in
            if let favicon = entry.faviconURL {
                _ = try SidebarItem.filter(key: item.id).updateAll(db, Column("favicon_url").set(to: favicon))
            }
            _ = try ArchiveEntry.deleteOne(db, key: id)
        }
        return try await self.item(item.id) ?? item
    }

    func deleteArchiveEntry(_ id: ArchiveEntryID) async throws {
        try await write { db in _ = try ArchiveEntry.deleteOne(db, key: id) }
    }

    /// Deletes archive entries older than `date`. Returns how many.
    @discardableResult
    func purgeArchive(olderThan date: Date) async throws -> Int {
        try await write { db in try ArchiveEntry.filter(Column("archived_at") < date).deleteAll(db) }
    }

    nonisolated private static func archiveRequest(_ space: SpaceID?) -> QueryInterfaceRequest<ArchiveEntry> {
        let request = ArchiveEntry.order(Column("archived_at").desc)
        return space.map { request.filter(Column("space_id") == $0) } ?? request
    }

    nonisolated private static func archiveTabs(_ items: [SidebarItem], at date: Date, reason: ArchiveEntry.Reason,
                                                _ db: Database) throws -> [ArchiveEntry] {
        try items.compactMap { item -> ArchiveEntry? in
            guard item.kind == .tab, let url = item.currentURL ?? item.pinnedURL else { return nil }
            let entry = ArchiveEntry(spaceID: item.spaceID, url: url, title: item.displayTitle,
                                     faviconURL: item.faviconURL, archivedAt: date, reason: reason)
            try entry.insert(db)
            return entry
        }
    }

    nonisolated private static func fetchStaleTabs(_ db: Database, now: Date) throws -> [SidebarItem] {
        let limits = Dictionary(uniqueKeysWithValues: try Space.fetchAll(db).map { ($0.id, $0.archiveAfterHours) })
        return try SidebarItem
            .filter(Column("section") == SidebarItem.Section.today && Column("kind") == SidebarItem.Kind.tab)
            .fetchAll(db)
            .filter { item in
                guard let hours = limits[item.spaceID].flatMap({ $0 }) else { return false }
                let lastUsed = item.lastActiveAt ?? item.createdAt
                return now.timeIntervalSince(lastUsed) > Double(hours) * 3600
            }
    }
}
