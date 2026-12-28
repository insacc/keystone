import AppKit
import BrowserCore

/// One row of the outline. A class because NSOutlineView tracks items by identity;
/// `SidebarRows` keeps the same object per key across reloads.
@MainActor
final class SidebarEntry: NSObject {
    enum Key: Hashable {
        case item(SidebarItemID)
        case divider
        case newTab
    }

    let key: Key
    var item: SidebarItem?
    var children: [SidebarEntry] = []

    init(key: Key) {
        self.key = key
    }

    var itemID: SidebarItemID? {
        if case .item(let id) = key { id } else { nil }
    }

    var isFolder: Bool { item?.kind == .folder }
    /// A folder that fills itself from a feed or GitHub.
    var isLiveFolder: Bool { isFolder && item.map { FolderPayload.decode($0).live != nil } ?? false }
    /// A split's tabs: shown inside its single row, not as children.
    var panes: [SidebarItem] = []

    /// The folder's collapsed state as the user last set it (ahead of the store write).
    var isCollapsed = false
    /// Whether this item is open, or anything inside it is.
    var containsOpenItem = false
    /// A folder that is collapsed, or inside a collapsed one, but still shows its open tabs.
    var showsOpenTabsOnly = false

    /// The children that have rows. `children` always holds all of them.
    var shownChildren: [SidebarEntry] {
        showsOpenTabsOnly ? children.filter(\.containsOpenItem) : children
    }
}

/// Folder state kept in the folder's payload.
struct FolderPayload: Codable, Equatable, Sendable {
    var collapsed = false
    /// Set for live folders only.
    var live: LiveFolderPayload?

    /// Through `JSONText`, whose dates are ISO 8601; a plain `JSONDecoder` fails on them.
    static func decode(_ item: SidebarItem) -> FolderPayload {
        (try? item.payload?.decode(FolderPayload.self)) ?? FolderPayload()
    }
}

/// Turns a space's contents into outline rows:
/// pinned items, the divider, "+ New Tab", then Today items.
@MainActor
final class SidebarRows {
    private(set) var roots: [SidebarEntry] = []
    private(set) var pinnedCount = 0
    private var cache: [SidebarEntry.Key: SidebarEntry] = [:]
    let divider = SidebarEntry(key: .divider)
    let newTab = SidebarEntry(key: .newTab)

    /// The (parent, id) shape, to tell structural changes from content-only ones.
    private(set) var shape: [Shape] = []
    private var openItems: Set<SidebarItemID> = []
    /// Folders showing open tabs only, each followed by its shown children.
    private var openTabsOnlyRows: [SidebarItemID] = []

    struct Shape: Equatable {
        var id: SidebarItemID
        var parent: SidebarItemID?
        var section: SidebarItem.Section
    }

    /// Rebuilds from `contents`. Returns whether the outline must reload: the structure
    /// changed, or the open tabs shown in collapsed folders did.
    @discardableResult
    func update(_ contents: SpaceContents, openItems: Set<SidebarItemID> = []) -> Bool {
        var used: [SidebarEntry.Key: SidebarEntry] = [:]
        var newShape: [Shape] = []
        func build(_ node: SpaceContents.Node) -> SidebarEntry {
            let key = SidebarEntry.Key.item(node.item.id)
            let entry = cache[key] ?? SidebarEntry(key: key)
            // Only a stored change counts: updates that arrive before the store write
            // must not undo the user's click, and neither must a live folder's refresh state.
            if cache[key] == nil || entry.item?.payload != node.item.payload {
                let isCollapsed = node.item.kind == .folder && FolderPayload.decode(node.item).collapsed
                let wasCollapsed = cache[key]?.item.map { FolderPayload.decode($0).collapsed }
                if isCollapsed != wasCollapsed { entry.isCollapsed = isCollapsed }
            }
            entry.item = node.item
            used[key] = entry
            newShape.append(Shape(id: node.item.id, parent: node.item.parentID, section: node.item.section))
            if node.item.kind == .split {
                entry.panes = node.children.map(\.item)
                entry.children = []
                newShape += entry.panes.map { Shape(id: $0.id, parent: $0.parentID, section: $0.section) }
            } else {
                entry.panes = []
                entry.children = node.children.map(build)
            }
            return entry
        }
        let pinned = contents.pinned.map(build)
        let today = contents.today.map(build)
        cache = used
        pinnedCount = pinned.count
        roots = pinned + [divider, newTab] + today
        let hasNewShape = newShape != shape
        shape = newShape
        self.openItems = openItems
        let previousRows = openTabsOnlyRows
        refreshOpenState()
        return hasNewShape || openTabsOnlyRows != previousRows
    }

    private func refreshOpenState() {
        openTabsOnlyRows = []
        for entry in roots { refreshOpenState(entry, insideCollapsed: false) }
    }

    /// Returns whether `entry` is open or contains something open.
    @discardableResult
    private func refreshOpenState(_ entry: SidebarEntry, insideCollapsed: Bool) -> Bool {
        let isFiltered = insideCollapsed || entry.isCollapsed
        var containsOpenItem = entry.itemID.map(openItems.contains) ?? false
        if entry.panes.contains(where: { openItems.contains($0.id) }) { containsOpenItem = true }
        for child in entry.children where refreshOpenState(child, insideCollapsed: isFiltered) {
            containsOpenItem = true
        }
        entry.containsOpenItem = containsOpenItem
        entry.showsOpenTabsOnly = entry.isFolder && isFiltered && containsOpenItem
        if entry.showsOpenTabsOnly {
            openTabsOnlyRows += ([entry] + entry.shownChildren).compactMap(\.itemID)
        }
        return containsOpenItem
    }

    /// Sets a folder's collapsed state. Expanding also expands the collapsed folders
    /// around it, or its contents would stay hidden. Returns the folders that changed.
    func setCollapsed(_ entry: SidebarEntry, _ collapsed: Bool) -> [SidebarEntry] {
        var changedFolders: [SidebarEntry] = []
        var current: SidebarEntry? = entry
        while let folder = current {
            if folder.isCollapsed != collapsed {
                folder.isCollapsed = collapsed
                changedFolders.append(folder)
            }
            current = collapsed ? nil : parent(of: folder)
        }
        refreshOpenState()
        return changedFolders
    }

    func entry(for id: SidebarItemID) -> SidebarEntry? { cache[.item(id)] }

    var todayRoots: [SidebarEntry] { Array(roots.dropFirst(pinnedCount + 2)) }
    var pinnedRoots: [SidebarEntry] { Array(roots.prefix(pinnedCount)) }

    /// The entry that contains `entry` (nil: a root).
    func parent(of entry: SidebarEntry) -> SidebarEntry? {
        entry.item?.parentID.flatMap { cache[.item($0)] }
    }

    /// Moves `entry` in the local model ahead of the store write, so the outline
    /// can animate. `index` is NSOutlineView's proposed child index (before removal).
    /// Returns the outline move to perform, or nil when nothing moves.
    func move(_ entry: SidebarEntry, toParent: SidebarEntry?, index: Int) -> OutlineMove? {
        let fromParent = parent(of: entry)
        let source = fromParent?.children ?? roots
        guard let fromIndex = source.firstIndex(where: { $0 === entry }) else { return nil }
        var target = index < 0 ? (toParent?.children.count ?? roots.count) : index
        if fromParent === toParent, fromIndex < target { target -= 1 }
        if fromParent === toParent, fromIndex == target { return nil }

        if let fromParent {
            fromParent.children.remove(at: fromIndex)
        } else {
            roots.remove(at: fromIndex)
            if fromIndex < pinnedCount { pinnedCount -= 1 }
        }
        if let toParent {
            toParent.children.insert(entry, at: min(target, toParent.children.count))
            entry.item?.parentID = toParent.itemID
            entry.item?.section = toParent.item?.section ?? .pinned
        } else {
            roots.insert(entry, at: min(target, roots.count))
            entry.item?.parentID = nil
            if target <= pinnedCount {
                pinnedCount += 1
                entry.item?.section = .pinned
            } else {
                entry.item?.section = .today
            }
        }
        return OutlineMove(fromParent: fromParent, fromIndex: fromIndex, toIndex: target)
    }

    /// Whether `candidate` is `entry` or inside it.
    func isWithin(_ candidate: SidebarEntry, _ entry: SidebarEntry) -> Bool {
        var current: SidebarEntry? = candidate
        while let node = current {
            if node === entry { return true }
            current = parent(of: node)
        }
        return false
    }
}

/// An outline row move: from a parent and index to an index in the new parent.
@MainActor
struct OutlineMove {
    var fromParent: SidebarEntry?
    var fromIndex: Int
    var toIndex: Int
}

/// Where a drop lands, in BrowserCore terms.
struct DropDestination: Equatable {
    var section: SidebarItem.Section
    var parent: SidebarItemID?
    var placement: Placement<SidebarItemID>
}

/// Maps NSOutlineView's proposed drop (parent row, child index) to a destination.
@MainActor
enum DropResolver {
    /// - Parameters:
    ///   - parent: the proposed parent entry (nil = top level).
    ///   - index: the proposed child index (-1 = onto `parent`).
    ///   - dragged: the item being moved (nil for a new tab from a URL drop).
    static func destination(rows: SidebarRows, parent: SidebarEntry?, index: Int,
                            dragged: SidebarEntry?) -> DropDestination? {
        if let parent {
            guard parent.isFolder, let folder = parent.item else { return nil }
            if parent.isLiveFolder { return nil }  // its source decides what is in it, and the order
            if let dragged, rows.isWithin(parent, dragged) { return nil }  // into itself
            // Onto the folder: after everything in it. Between rows: `index` counts shown rows.
            let siblings = (index < 0 ? parent.children : parent.shownChildren).compactMap(\.itemID)
            return DropDestination(section: folder.section, parent: folder.id,
                                   placement: placement(in: siblings, at: index < 0 ? siblings.count : index,
                                                        excluding: dragged?.itemID))
        }
        let pinned = rows.pinnedCount
        if index < 0 { return nil }
        if index <= pinned {
            let siblings = rows.pinnedRoots.compactMap(\.itemID)
            return DropDestination(section: .pinned, parent: nil,
                                   placement: placement(in: siblings, at: index, excluding: dragged?.itemID))
        }
        // Folders stay in Pinned (Arc keeps Today flat).
        if dragged?.isFolder == true { return nil }
        let siblings = rows.todayRoots.compactMap(\.itemID)
        let todayIndex = max(0, index - (pinned + 2))
        return DropDestination(section: .today, parent: nil,
                               placement: placement(in: siblings, at: todayIndex, excluding: dragged?.itemID))
    }

    /// `.before` the sibling at `index` (skipping the dragged item), else `.bottom`.
    static func placement(in siblings: [SidebarItemID], at index: Int,
                          excluding dragged: SidebarItemID?) -> Placement<SidebarItemID> {
        var position = index
        while position < siblings.count {
            if siblings[position] != dragged { return .before(siblings[position]) }
            position += 1
        }
        if let last = siblings.last(where: { $0 != dragged }) { return .after(last) }
        return .bottom
    }
}
