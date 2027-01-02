import Foundation
import GRDB

/// The persisted browser state and every operation on it.
///
/// Main-actor facing: call it from UI code. Reads and writes are `async` and
/// run on GRDB's database queue, never blocking the main thread. Observe data
/// with the `observe…` streams; they yield the current value, then every change.
///
/// Frequent updates (tab title/URL/favicon, last-active times) go through
/// `updateTab(_:…)` and `markActive(_:)`, which are batched and written at
/// most `flushInterval` later (default 0.5 s). Call `flush()` before quitting.
@MainActor
public final class BrowserStore {
    let database: any DatabaseWriter
    /// Nothing in this store reaches the disk.
    public let isInMemory: Bool
    /// Delay before batched updates are written.
    public var flushInterval: Duration = .milliseconds(500)

    private var pendingTabUpdates: [SidebarItemID: TabUpdate] = [:]
    private var flushTask: Task<Void, Never>?
    private let now: @Sendable () -> Date
    /// `discard()` ran: the data is gone and updates are dropped.
    private var isDiscarded = false

    /// Opens (creating if needed) the database at `url`, migrates it and seeds a first run.
    public static func open(at url: URL) throws -> BrowserStore {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var config = Configuration()
        config.foreignKeysEnabled = true
        let pool = try DatabasePool(path: url.path, configuration: config)
        return try BrowserStore(database: pool)
    }

    /// An empty in-memory store (incognito windows, tests, previews).
    public static func inMemory(now: @escaping @Sendable () -> Date = Date.init) throws -> BrowserStore {
        var config = Configuration()
        config.foreignKeysEnabled = true
        return try BrowserStore(database: DatabaseQueue(configuration: config), isInMemory: true, now: now)
    }

    init(database: any DatabaseWriter, isInMemory: Bool = false,
         now: @escaping @Sendable () -> Date = Date.init) throws {
        self.database = database
        self.isInMemory = isInMemory
        self.now = now
        try Schema.migrator.migrate(database)
        try database.write { db in try Self.seedIfEmpty(db) }
    }

    /// Default profile and a "Home" space on first run.
    nonisolated private static func seedIfEmpty(_ db: Database) throws {
        guard try Profile.fetchCount(db) == 0 else { return }
        let profile = Profile(name: "Default", storageDir: "Default")
        try profile.insert(db)
        try Space(name: "Home", icon: "house", profileID: profile.id, sortKey: SortKey.between(nil, nil)).insert(db)
    }

    var currentDate: Date { now() }

    // MARK: Observation

    /// Streams `fetch` now and after every committed change it depends on.
    public func observe<Value: Sendable>(
        _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncThrowingStream<Value, any Error> {
        let observation = ValueObservation.tracking(fetch)
        let values = observation.values(in: database)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in values { continuation.yield(value) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func read<Value: Sendable>(_ body: @escaping @Sendable (Database) throws -> Value) async throws -> Value {
        try await database.read(body)
    }

    func write<Value: Sendable>(_ body: @escaping @Sendable (Database) throws -> Value) async throws -> Value {
        try await database.write(body)
    }

    // MARK: Batched tab updates

    /// What changed about a tab; nil fields are left alone.
    public struct TabUpdate: Sendable, Equatable {
        public var url: String?
        public var title: String?
        public var faviconURL: String?
        public var lastActiveAt: Date?

        public init(url: String? = nil, title: String? = nil, faviconURL: String? = nil, lastActiveAt: Date? = nil) {
            self.url = url
            self.title = title
            self.faviconURL = faviconURL
            self.lastActiveAt = lastActiveAt
        }

        mutating func merge(_ newer: TabUpdate) {
            url = newer.url ?? url
            title = newer.title ?? title
            faviconURL = newer.faviconURL ?? faviconURL
            lastActiveAt = newer.lastActiveAt ?? lastActiveAt
        }
    }

    /// Records a tab's URL/title/favicon. Batched; written within `flushInterval`.
    public func updateTab(_ id: SidebarItemID, url: String? = nil, title: String? = nil, faviconURL: String? = nil) {
        enqueue(id, TabUpdate(url: url, title: title, faviconURL: faviconURL))
    }

    /// Records that a tab was just used (drives auto-archiving). Batched.
    public func markActive(_ id: SidebarItemID, at date: Date? = nil) {
        enqueue(id, TabUpdate(lastActiveAt: date ?? currentDate))
    }

    /// Number of items with unsaved batched updates.
    public var pendingUpdateCount: Int { pendingTabUpdates.count }

    private func enqueue(_ id: SidebarItemID, _ update: TabUpdate) {
        guard !isDiscarded else { return }
        pendingTabUpdates[id, default: TabUpdate()].merge(update)
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard flushTask == nil, !isDiscarded else { return }
        let interval = flushInterval
        flushTask = Task { [weak self] in
            guard (try? await Task.sleep(for: interval)) != nil, let self else { return }
            // Detach first: flush() cancels a pending task, which must not be this one.
            self.flushTask = nil
            await self.flush()
        }
    }

    /// Writes every batched update now.
    public func flush() async {
        flushTask?.cancel()
        flushTask = nil
        let updates = pendingTabUpdates
        pendingTabUpdates.removeAll()
        guard !updates.isEmpty else { return }
        do {
            try await write { db in
                for (id, update) in updates {
                    var assignments: [ColumnAssignment] = []
                    if let url = update.url { assignments.append(Column("current_url").set(to: url)) }
                    if let title = update.title { assignments.append(Column("title").set(to: title)) }
                    if let favicon = update.faviconURL { assignments.append(Column("favicon_url").set(to: favicon)) }
                    if let active = update.lastActiveAt { assignments.append(Column("last_active_at").set(to: active)) }
                    guard !assignments.isEmpty else { continue }
                    _ = try SidebarItem.filter(key: id).updateAll(db, assignments)
                }
            }
        } catch {
            guard !isDiscarded else { return }
            // Keep the updates for the next attempt rather than dropping them.
            for (id, update) in updates where pendingTabUpdates[id] == nil {
                pendingTabUpdates[id] = update
            }
            scheduleFlush()
        }
    }

    // MARK: Discarding

    /// Erases an in-memory store for good; later writes fail or do nothing.
    public func discard() {
        precondition(isInMemory, "discard() would erase a saved database")
        guard !isDiscarded else { return }
        flushTask?.cancel()
        flushTask = nil
        pendingTabUpdates.removeAll()
        isDiscarded = true
        try? database.erase()
        try? database.close()
    }
}

public enum BrowserStoreError: Error, Equatable, Sendable {
    case notFound(String)
    case invalidMove(String)
    case lastSpace
}
