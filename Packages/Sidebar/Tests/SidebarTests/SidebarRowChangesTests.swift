import BrowserCore
@testable import Sidebar
import Testing

/// Today tabs t0…t(count-1), and a Pinned folder holding f0 and f1.
@MainActor
private struct RowLayout {
    let space = SpaceID()
    var today: [SidebarItem]
    var folder: SidebarItem
    var folderTabs: [SidebarItem]

    init(todayCount: Int = 4) {
        let space = space
        func item(_ kind: SidebarItem.Kind, _ title: String, in parent: SidebarItemID?, _ key: String,
                  section: SidebarItem.Section) -> SidebarItem {
            SidebarItem(spaceID: space, parentID: parent, kind: kind, section: section, title: title, sortKey: key,
                        createdAt: .now)
        }
        today = (0..<todayCount).map { item(.tab, "t\($0)", in: nil, "k\(10 + $0)", section: .today) }
        let folder = item(.folder, "Folder", in: nil, "a", section: .pinned)
        self.folder = folder
        folderTabs = (0..<2).map { item(.tab, "f\($0)", in: folder.id, "k\(10 + $0)", section: .pinned) }
    }

    var contents: SpaceContents { SpaceContents(items: [folder] + folderTabs + today) }

    /// Diffs the rows shown before and after `change`.
    func changes(_ change: (inout RowLayout) throws -> Void) rethrows -> SidebarRows.RowChanges? {
        let rows = SidebarRows()
        rows.update(contents)
        let before = rows.displayedRows()
        var next = self
        try change(&next)
        rows.update(next.contents)
        return SidebarRows.rowChanges(from: before, to: rows.displayedRows())
    }
}

@MainActor
@Test func closingATabRemovesOnlyItsRow() throws {
    let layout = RowLayout()
    let changes = try #require(layout.changes { $0.today.remove(at: 1) })
    #expect(changes.insertions.isEmpty)
    #expect(changes.removals.count == 1)
    let removal = try #require(changes.removals.first)
    #expect(removal.parent == nil)
    // Folder, divider, "+ New Tab", then t0 and t1: t1 is the fifth row.
    #expect(removal.indexes == [4])
}

@MainActor
@Test func closingATabInAFolderRemovesItUnderTheFolder() throws {
    let layout = RowLayout()
    let changes = try #require(layout.changes { $0.folderTabs.remove(at: 0) })
    let removal = try #require(changes.removals.first)
    #expect(removal.parent?.itemID == layout.folder.id)
    #expect(removal.indexes == [0])
}

@MainActor
@Test func openingATabInsertsItsRow() throws {
    let layout = RowLayout()
    let changes = try #require(layout.changes { next in
        next.today.insert(SidebarItem(spaceID: next.space, kind: .tab, section: .today, title: "new", sortKey: "k00",
                                      createdAt: .now), at: 0)
    })
    #expect(changes.removals.isEmpty)
    #expect(changes.insertions.first?.indexes == [3])
    #expect(changes.insertedFolders.isEmpty)
}

@MainActor
@Test func aMoveBetweenParentsReloads() throws {
    let layout = RowLayout()
    #expect(layout.changes { next in
        next.folderTabs[0].parentID = nil
        next.folderTabs[0].section = .today
    } == nil)
}

@MainActor
@Test func aReorderReloads() throws {
    let layout = RowLayout()
    #expect(layout.changes { next in
        next.today[0].sortKey = "k99"
    } == nil)
}

@MainActor
@Test func collapsingAShownFolderReloads() throws {
    let layout = RowLayout()
    #expect(try layout.changes { next in
        next.folder.payload = try JSONText(FolderPayload(collapsed: true))
    } == nil)
}

@MainActor
@Test func manyChangesReload() throws {
    let layout = RowLayout(todayCount: SidebarRows.maxAnimatedRowChanges + 1)
    #expect(layout.changes { $0.today = [] } == nil)
    #expect(layout.changes { $0.today.removeLast(SidebarRows.maxAnimatedRowChanges) } != nil)
}

@MainActor
@Test func aChangeInsideANestedCollapsedFolderReloadsTheShownAncestor() throws {
    let space = SpaceID()
    var outer = SidebarItem(spaceID: space, kind: .folder, section: .pinned, title: "A", sortKey: "a",
                            createdAt: .now)
    outer.payload = try JSONText(FolderPayload(collapsed: true))
    let inner = SidebarItem(spaceID: space, parentID: outer.id, kind: .folder, section: .pinned, title: "B",
                            sortKey: "a", createdAt: .now)
    let tabs = (0..<2).map {
        SidebarItem(spaceID: space, parentID: inner.id, kind: .tab, section: .pinned, title: "b\($0)",
                    sortKey: "k\($0)", createdAt: .now)
    }
    let rows = SidebarRows()
    rows.update(SpaceContents(items: [outer, inner] + tabs))
    let before = rows.displayedRows()
    let childrenBefore = rows.folderChildren()
    rows.update(SpaceContents(items: [outer, inner, tabs[1]]))

    let changes = try #require(SidebarRows.rowChanges(from: before, to: rows.displayedRows()))
    #expect(changes.isEmpty)
    let hidden = rows.hiddenChangedFolders(since: childrenBefore)
    #expect(hidden.map(\.itemID) == [inner.id])
    // Only A (a root) has a row: B sits inside collapsed A, so A reloads.
    let outerEntry = try #require(rows.entry(for: outer.id))
    let reloads = rows.foldersToReload(hidden) { $0 === outerEntry }
    #expect(reloads.map(\.itemID) == [outer.id])
    // B with a row of its own reloads itself.
    #expect(rows.foldersToReload(hidden) { _ in true }.map(\.itemID) == [inner.id])
}

@MainActor
@Test func contentOnlyChangesAreEmpty() throws {
    let layout = RowLayout()
    let changes = try #require(layout.changes { $0.today[2].title = "renamed" })
    #expect(changes.isEmpty)
}
