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
    /// A split's tabs: shown inside its single row, not as children.
    var panes: [SidebarItem] = []
}

/// Folder state kept in the folder's payload.
struct FolderPayload: Codable, Equatable {
    var collapsed = false

    static func decode(_ item: SidebarItem) -> FolderPayload {
        guard let raw = item.payload?.rawValue.data(using: .utf8) else { return FolderPayload() }
        return (try? JSONDecoder().decode(FolderPayload.self, from: raw)) ?? FolderPayload()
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

    struct Shape: Equatable {
        var id: SidebarItemID
        var parent: SidebarItemID?
        var section: SidebarItem.Section
    }

    /// Rebuilds from `contents`. Returns whether the structure changed.
    @discardableResult
    func update(_ contents: SpaceContents) -> Bool {
        var used: [SidebarEntry.Key: SidebarEntry] = [:]
        var newShape: [Shape] = []
        func build(_ node: SpaceContents.Node) -> SidebarEntry {
            let key = SidebarEntry.Key.item(node.item.id)
            let entry = cache[key] ?? SidebarEntry(key: key)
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
        let changed = newShape != shape
        shape = newShape
        return changed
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
            if let dragged, rows.isWithin(parent, dragged) { return nil }  // into itself
            let siblings = parent.children.compactMap(\.itemID)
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
