import Foundation

/// Zen's spaces ("workspaces"), Essentials, pinned tabs, folders and open tabs,
/// from `zen-sessions.jsonlz4` in the profile folder. The structure is
/// described in docs/zen-import.md.
enum ZenSessionReader {
    static func read(_ data: Data) throws -> (spaces: [ImportedSpace], favorites: [ImportedLink]) {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], []) }
        let tabs = json["tabs"] as? [[String: Any]] ?? []
        let folders = Dictionary((json["folders"] as? [[String: Any]] ?? []).compactMap { folder in
            (folder["id"] as? String).map { ($0, folder) }
        }, uniquingKeysWith: { first, _ in first })
        var builders: [String: PinnedTreeBuilder] = [:]
        var today: [String: [ImportedLink]] = [:]
        var favorites: [ImportedLink] = []

        for tab in tabs where tab["zenIsGlance"] as? Bool != true && tab["zenIsEmpty"] as? Bool != true {
            guard let link = link(for: tab) else { continue }
            if tab["zenEssential"] as? Bool == true {
                if !favorites.contains(where: { $0.url == link.url }) { favorites.append(link) }
                continue
            }
            let space = tab["zenWorkspace"] as? String ?? ""
            if tab["pinned"] as? Bool == true {
                let folder = (tab["groupId"] as? String).flatMap { folders[$0] != nil ? $0 : nil }
                builders[space, default: PinnedTreeBuilder(folders: folders)].add(link, inFolder: folder)
            } else {
                today[space, default: []].append(link)
            }
        }
        // Folders with nothing in them still come across, at the end.
        for (id, folder) in folders.sorted(by: { $0.key < $1.key }) where folder["pinned"] as? Bool != false {
            guard let space = folder["workspaceId"] as? String else { continue }
            builders[space, default: PinnedTreeBuilder(folders: folders)].ensureFolder(id)
        }

        let spaces = (json["spaces"] as? [[String: Any]] ?? []).compactMap { space -> ImportedSpace? in
            guard let id = space["uuid"] as? String else { return nil }
            let icon = (space["icon"] as? String).flatMap { $0.isEmpty || $0.hasPrefix("chrome:") ? nil : $0 }
            return ImportedSpace(id: id, name: space["name"] as? String ?? "Space", icon: icon,
                                 colorHex: ColorSearch.firstHex(in: (space["theme"] as? [String: Any])?["gradientColors"]),
                                 pinned: builders[id]?.nodes ?? [], today: today[id] ?? [])
        }
        return (spaces, favorites)
    }

    /// A pinned tab keeps the page it was pinned with; other tabs, their current page.
    private static func link(for tab: [String: Any]) -> ImportedLink? {
        let entries = tab["entries"] as? [[String: Any]] ?? []
        let index = (tab["index"] as? Int).map { min(max($0, 1), entries.count) - 1 } ?? entries.count - 1
        let current = entries.indices.contains(index) ? entries[index] : nil
        let initial = (tab["_zenPinnedInitialState"] as? [String: Any])?["entry"] as? [String: Any]
        let pinned = tab["pinned"] as? Bool == true
        let source = pinned ? (initial ?? current) : current
        guard let url = source?["url"] as? String ?? current?["url"] as? String, ImportedLink.isImportable(url) else {
            return nil
        }
        // The session can hold the icon itself (`data:image/…`) instead of its address.
        let favicon = (tab["image"] as? String).flatMap { image in
            ImportedLink.isImportable(image) || image.hasPrefix("data:image/") ? image : nil
        }
        return ImportedLink(url: url, title: source?["title"] as? String ?? "", faviconURL: favicon)
    }
}

/// Builds a space's pinned tree from tabs in sidebar order: a folder takes the
/// place of the first tab found in it (or in a folder inside it).
struct PinnedTreeBuilder {
    private enum Slot {
        case link(ImportedLink)
        case folder(String)
    }

    /// Folder id → folder object (`name`, `parentId`).
    let folders: [String: [String: Any]]
    private var root: [Slot] = []
    private var contents: [String: [Slot]] = [:]
    private var placed: Set<String> = []

    init(folders: [String: [String: Any]]) {
        self.folders = folders
    }

    mutating func add(_ link: ImportedLink, inFolder folder: String?) {
        guard let folder else {
            root.append(.link(link))
            return
        }
        ensureFolder(folder)
        contents[folder, default: []].append(.link(link))
    }

    mutating func ensureFolder(_ id: String, depth: Int = 0) {
        guard !placed.contains(id), depth < 32 else { return }
        placed.insert(id)
        if let parent = folders[id]?["parentId"] as? String, folders[parent] != nil {
            ensureFolder(parent, depth: depth + 1)
            contents[parent, default: []].append(.folder(id))
        } else {
            root.append(.folder(id))
        }
    }

    var nodes: [ImportedNode] { convert(root, depth: 0) }

    private func convert(_ slots: [Slot], depth: Int) -> [ImportedNode] {
        guard depth < 32 else { return [] }
        return slots.map { slot in
            switch slot {
            case let .link(link):
                return .link(link)
            case let .folder(id):
                let title = folders[id]?["name"] as? String ?? "Folder"
                return .folder(title: title.isEmpty ? "Folder" : title, children: convert(contents[id] ?? [], depth: depth + 1))
            }
        }
    }
}
