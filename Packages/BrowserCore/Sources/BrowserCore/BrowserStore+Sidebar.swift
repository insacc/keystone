import Foundation
import GRDB

/// A space's sidebar as a tree: pinned and today sections, folders with children.
public struct SpaceContents: Sendable, Equatable {
    public struct Node: Sendable, Equatable, Identifiable {
        public var item: SidebarItem
        public var children: [Node]
        public var id: SidebarItemID { item.id }
    }

    public var pinned: [Node]
    public var today: [Node]

    /// Builds the tree from a flat list (any order).
    public init(items: [SidebarItem]) {
        let byParent = Dictionary(grouping: items) { $0.parentID }
        func nodes(_ parent: SidebarItemID?, _ section: SidebarItem.Section) -> [Node] {
            (byParent[parent] ?? [])
                .filter { $0.section == section }
                .sorted { $0.sortKey < $1.sortKey }
                .map { Node(item: $0, children: nodes($0.id, section)) }
        }
        pinned = nodes(nil, .pinned)
        today = nodes(nil, .today)
    }

    /// Every item, depth first, in display order.
    public var flattened: [SidebarItem] {
        func walk(_ nodes: [Node]) -> [SidebarItem] { nodes.flatMap { [$0.item] + walk($0.children) } }
        return walk(pinned) + walk(today)
    }
}

// Sidebar items.
public extension BrowserStore {
    func item(_ id: SidebarItemID) async throws -> SidebarItem? {
        try await read { db in try SidebarItem.fetchOne(db, key: id) }
    }

    /// Every item of a space, ordered by section, parent and sort key.
    func items(in space: SpaceID) async throws -> [SidebarItem] {
        try await read { db in try Self.fetchItems(db, space: space) }
    }

    func contents(of space: SpaceID) async throws -> SpaceContents {
        SpaceContents(items: try await items(in: space))
    }

    func observeContents(of space: SpaceID) -> AsyncThrowingStream<SpaceContents, any Error> {
        observe { db in SpaceContents(items: try Self.fetchItems(db, space: space)) }
    }

    /// Adds a tab. New tabs go to the top of Today unless placed elsewhere.
    @discardableResult
    func createTab(in space: SpaceID, url: String, title: String = "", section: SidebarItem.Section = .today,
                   parent: SidebarItemID? = nil, placement: Placement<SidebarItemID> = .top) async throws -> SidebarItem {
        let now = currentDate
        return try await insertItem(SidebarItem(
            spaceID: space, parentID: parent, kind: .tab, section: section,
            pinnedURL: section == .pinned ? url : nil, currentURL: url, title: title, sortKey: "",
            lastActiveAt: now, createdAt: now
        ), placement: placement)
    }

    @discardableResult
    func createFolder(in space: SpaceID, title: String, section: SidebarItem.Section = .pinned,
                      parent: SidebarItemID? = nil, placement: Placement<SidebarItemID> = .bottom) async throws -> SidebarItem {
        try await insertItem(SidebarItem(spaceID: space, parentID: parent, kind: .folder, section: section,
                                         title: title, sortKey: "", createdAt: currentDate), placement: placement)
    }

    /// Inserts any item (splits, notes, …) at `placement`; its `sortKey` is replaced.
    @discardableResult
    func insertItem(_ item: SidebarItem, placement: Placement<SidebarItemID>) async throws -> SidebarItem {
        try await write { db in
            var item = item
            try Self.validateParent(db, item.parentID, space: item.spaceID, moving: nil)
            item.sortKey = try Ordering.key(for: placement, in: try Self.siblings(
                db, space: item.spaceID, section: item.section, parent: item.parentID, excluding: nil))
            try item.insert(db)
            return item
        }
    }

    /// Moves an item (and a folder's contents) to another place, section or space.
    func moveItem(_ id: SidebarItemID, to space: SpaceID, section: SidebarItem.Section, parent: SidebarItemID? = nil,
                  placement: Placement<SidebarItemID>) async throws {
        try await write { db in
            guard var item = try SidebarItem.fetchOne(db, key: id) else { throw BrowserStoreError.notFound("\(id)") }
            try Self.validateParent(db, parent, space: space, moving: id)
            item.sortKey = try Ordering.key(for: placement, in: try Self.siblings(
                db, space: space, section: section, parent: parent, excluding: id))
            item.spaceID = space
            item.section = section
            item.parentID = parent
            try item.update(db)
            // Descendants follow their folder.
            for descendant in try Self.descendants(db, of: id) {
                var moved = descendant
                moved.spaceID = space
                moved.section = section
                try moved.update(db)
            }
        }
    }

    /// Moves a tab to Pinned (remembering its current URL as the pinned one).
    func pin(_ id: SidebarItemID, parent: SidebarItemID? = nil, placement: Placement<SidebarItemID> = .bottom) async throws {
        guard let item = try await item(id) else { throw BrowserStoreError.notFound("\(id)") }
        try await moveItem(id, to: item.spaceID, section: .pinned, parent: parent, placement: placement)
        try await write { db in
            guard var pinned = try SidebarItem.fetchOne(db, key: id) else { return }
            if pinned.kind == .tab { pinned.pinnedURL = pinned.currentURL ?? pinned.pinnedURL }
            try pinned.update(db)
        }
    }

    /// Moves an item to the top of Today and forgets its pinned URL.
    func unpin(_ id: SidebarItemID) async throws {
        guard let item = try await item(id) else { throw BrowserStoreError.notFound("\(id)") }
        try await moveItem(id, to: item.spaceID, section: .today, parent: nil, placement: .top)
        try await write { db in
            guard var unpinned = try SidebarItem.fetchOne(db, key: id) else { return }
            unpinned.pinnedURL = nil
            try unpinned.update(db)
        }
    }

    /// Sets (or with nil/empty clears) the user's name for an item.
    func rename(_ id: SidebarItemID, to title: String?) async throws {
        try await updateItem(id) { $0.titleOverride = (title?.isEmpty ?? true) ? nil : title }
    }

    func setPayload(_ id: SidebarItemID, _ payload: JSONText?) async throws {
        try await updateItem(id) { $0.payload = payload }
    }

    /// Changes an item's fields in place (not its id, position or space).
    func updateItem(_ id: SidebarItemID, _ change: @escaping @Sendable (inout SidebarItem) -> Void) async throws {
        try await write { db in
            guard var item = try SidebarItem.fetchOne(db, key: id) else { throw BrowserStoreError.notFound("\(id)") }
            let fixed = (item.spaceID, item.section, item.parentID, item.sortKey)
            change(&item)
            item.id = id
            (item.spaceID, item.section, item.parentID, item.sortKey) = fixed
            try item.update(db)
        }
    }

    /// Deletes an item and everything inside it, without archiving.
    func deleteItem(_ id: SidebarItemID) async throws {
        try await write { db in _ = try SidebarItem.deleteOne(db, key: id) }
    }

    // MARK: Queries used inside transactions

    nonisolated internal static func fetchItems(_ db: Database, space: SpaceID) throws -> [SidebarItem] {
        try SidebarItem.filter(Column("space_id") == space)
            .order(Column("section"), Column("parent_id"), Column("sort_key"))
            .fetchAll(db)
    }

    nonisolated internal static func siblings(_ db: Database, space: SpaceID, section: SidebarItem.Section,
                                              parent: SidebarItemID?, excluding: SidebarItemID?)
        throws -> [(id: SidebarItemID, key: String)] {
        var request = SidebarItem.filter(Column("space_id") == space && Column("section") == section)
        request = parent.map { request.filter(Column("parent_id") == $0) } ?? request.filter(Column("parent_id") == nil)
        if let excluding { request = request.filter(Column("id") != excluding) }
        return try request.order(Column("sort_key")).fetchAll(db).map { ($0.id, $0.sortKey) }
    }

    nonisolated internal static func descendants(_ db: Database, of id: SidebarItemID) throws -> [SidebarItem] {
        var result: [SidebarItem] = []
        var frontier = [id]
        while let next = frontier.popLast() {
            let children = try SidebarItem.filter(Column("parent_id") == next).fetchAll(db)
            result += children
            frontier += children.map(\.id)
        }
        return result
    }

    /// Parents must be folders or splits in the same space, and never the moved item or inside it.
    nonisolated private static func validateParent(_ db: Database, _ parent: SidebarItemID?, space: SpaceID,
                                                   moving: SidebarItemID?) throws {
        guard let parent else { return }
        guard let folder = try SidebarItem.fetchOne(db, key: parent) else { throw BrowserStoreError.notFound("\(parent)") }
        guard folder.kind == .folder || folder.kind == .split, folder.spaceID == space else {
            throw BrowserStoreError.invalidMove("parent \(parent) is not a folder in space \(space)")
        }
        if let moving {
            let inside = try descendants(db, of: moving).map(\.id)
            if parent == moving || inside.contains(parent) {
                throw BrowserStoreError.invalidMove("cannot move \(moving) into itself")
            }
        }
    }
}
