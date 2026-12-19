import AppKit

extension SidebarRows {
    /// The rows the outline shows directly under one parent (nil: the top level).
    struct DisplayedChildren {
        let parent: SidebarEntry?
        let rows: [SidebarEntry]
    }

    /// Rows removed and inserted under each parent. Removal indexes refer to the old
    /// rows, insertion indexes to the new ones (NSOutlineView's batch-update order).
    struct RowChanges {
        var removals: [(parent: SidebarEntry?, indexes: IndexSet)] = []
        var insertions: [(parent: SidebarEntry?, indexes: IndexSet)] = []
        var insertedFolders: [SidebarEntry] = []
        /// Natively collapsed folders whose children changed: the outline's cache of them is stale.
        var hiddenChangedFolders: [SidebarEntry] = []
        var isEmpty: Bool { removals.isEmpty && insertions.isEmpty }
    }

    /// Above this many rows removed plus inserted, a reload replaces the animation.
    static let maxAnimatedRowChanges = 12

    /// What the outline shows now, keyed by parent (nil key: the top level).
    /// Take it before `update`, which changes the same entry objects.
    func displayedRows() -> [SidebarEntry.Key?: DisplayedChildren] {
        var result: [SidebarEntry.Key?: DisplayedChildren] = [nil: DisplayedChildren(parent: nil, rows: roots)]
        func walk(_ entries: [SidebarEntry]) {
            for entry in entries where entry.isFolder && (!entry.isCollapsed || entry.showsOpenTabsOnly) {
                result[entry.key] = DisplayedChildren(parent: entry, rows: entry.shownChildren)
                walk(entry.shownChildren)
            }
        }
        walk(roots)
        return result
    }

    /// Every folder's children, shown or not, keyed by the folder.
    func folderChildren() -> [SidebarEntry.Key: [SidebarEntry]] {
        var result: [SidebarEntry.Key: [SidebarEntry]] = [:]
        func walk(_ entries: [SidebarEntry]) {
            for entry in entries where entry.isFolder {
                result[entry.key] = entry.children
                walk(entry.children)
            }
        }
        walk(roots)
        return result
    }

    /// The folders not shown expanded whose children changed since `before` (from `folderChildren()`).
    func hiddenChangedFolders(since before: [SidebarEntry.Key: [SidebarEntry]]) -> [SidebarEntry] {
        let displayed = displayedRows()
        return before.compactMap { key, children in
            guard displayed[key] == nil, case .item(let id) = key, let folder = entry(for: id),
                  !Self.sameEntries(folder.children, children) else { return nil }
            return folder
        }
    }

    /// The folders to reload with their children so the outline drops its stale cache of
    /// `folders`: for each, the nearest folder (itself or an ancestor) that has a row. A
    /// folder inside a natively collapsed folder has no row of its own; reloading the
    /// collapsed ancestor's children reloads it too. Each folder appears once.
    func foldersToReload(_ folders: [SidebarEntry], hasRow: (SidebarEntry) -> Bool) -> [SidebarEntry] {
        var result: [SidebarEntry] = []
        var seen: Set<ObjectIdentifier> = []
        for folder in folders {
            var current: SidebarEntry? = folder
            while let candidate = current, !hasRow(candidate) { current = parent(of: candidate) }
            guard let shown = current, seen.insert(ObjectIdentifier(shown)).inserted else { continue }
            result.append(shown)
        }
        return result
    }

    /// The removals and insertions that turn `before` into `after`, or nil when they
    /// cannot be animated safely and the outline must reload: an entry moved to another
    /// parent, kept entries were reordered, a shown folder was expanded or collapsed, or
    /// too many rows changed.
    static func rowChanges(from before: [SidebarEntry.Key?: DisplayedChildren],
                           to after: [SidebarEntry.Key?: DisplayedChildren]) -> RowChanges? {
        guard !movesOrReexpands(from: before, to: after) else { return nil }
        var changes = RowChanges()
        var changedCount = 0
        // The top level first; the order of folders does not matter to the batch.
        let keys = after.keys.filter { before[$0] != nil }.sorted { $0 == nil && $1 != nil }
        for key in keys {
            guard let old = before[key], let new = after[key] else { continue }
            let oldIDs = Set(old.rows.map { ObjectIdentifier($0) })
            let newIDs = Set(new.rows.map { ObjectIdentifier($0) })
            let keptBefore = old.rows.filter { newIDs.contains(ObjectIdentifier($0)) }
            let keptAfter = new.rows.filter { oldIDs.contains(ObjectIdentifier($0)) }
            guard sameEntries(keptBefore, keptAfter) else { return nil }
            let removed = IndexSet(old.rows.indices.filter { !newIDs.contains(ObjectIdentifier(old.rows[$0])) })
            let inserted = IndexSet(new.rows.indices.filter { !oldIDs.contains(ObjectIdentifier(new.rows[$0])) })
            changedCount += removed.count + inserted.count
            if changedCount > maxAnimatedRowChanges { return nil }
            if !removed.isEmpty { changes.removals.append((parent: new.parent, indexes: removed)) }
            if !inserted.isEmpty { changes.insertions.append((parent: new.parent, indexes: inserted)) }
            changes.insertedFolders += inserted.map { new.rows[$0] }.filter(\.isFolder)
        }
        return changes
    }

    /// Whether a shown entry moved to another parent, or a shown folder was expanded or
    /// collapsed: a folder listed in one snapshot only while its own row is in both.
    /// Folders listed in one snapshot only because their row comes or goes do not count:
    /// their rows go with them.
    private static func movesOrReexpands(from before: [SidebarEntry.Key?: DisplayedChildren],
                                         to after: [SidebarEntry.Key?: DisplayedChildren]) -> Bool {
        let parentsBefore = parentKeys(before)
        let parentsAfter = parentKeys(after)
        let moves = parentsBefore.contains { entry, parentBefore in
            parentsAfter[entry].map { $0 != parentBefore } ?? false
        }
        if moves { return true }
        func isShownInBoth(_ folder: SidebarEntry) -> Bool {
            let id = ObjectIdentifier(folder)
            return parentsBefore[id] != nil && parentsAfter[id] != nil
        }
        let onlyBefore = before.filter { after[$0.key] == nil }.values
        let onlyAfter = after.filter { before[$0.key] == nil }.values
        return (Array(onlyBefore) + Array(onlyAfter)).contains { $0.parent.map(isShownInBoth) ?? false }
    }

    /// Each shown entry's parent key (nil: the top level).
    private static func parentKeys(_ snapshot: [SidebarEntry.Key?: DisplayedChildren])
        -> [ObjectIdentifier: SidebarEntry.Key?] {
        var result: [ObjectIdentifier: SidebarEntry.Key?] = [:]
        for (key, children) in snapshot {
            for row in children.rows { result[ObjectIdentifier(row)] = .some(key) }
        }
        return result
    }

    private static func sameEntries(_ left: [SidebarEntry], _ right: [SidebarEntry]) -> Bool {
        left.count == right.count && zip(left, right).allSatisfy { $0 === $1 }
    }
}
