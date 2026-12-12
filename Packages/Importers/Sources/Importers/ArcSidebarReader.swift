import Foundation

/// Arc's spaces, Favorites, pinned tabs, folders and open tabs, from
/// `StorableSidebar.json`. Built from Arc's publicly known file layout,
/// described in docs/arc-import.md, and lenient: whatever it does not
/// recognise is skipped, not fatal.
enum ArcSidebarReader {
    static func read(_ data: Data) throws -> (spaces: [ImportedSpace], favorites: [ImportedLink]) {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], []) }
        // `sidebar.containers` holds a `global` entry and the one with spaces and items.
        let sidebar = json["sidebar"] as? [String: Any] ?? json
        let containers = sidebar["containers"] as? [Any] ?? []
        guard let main = containers.compactMap({ $0 as? [String: Any] }).first(where: { $0["spaces"] != nil }) else {
            return ([], [])
        }
        // Arc stores spaces and items as flat arrays alternating id, object.
        let items = Dictionary(objects(in: main["items"]).compactMap { item in
            (item["id"] as? String).map { ($0, item) }
        }, uniquingKeysWith: { first, _ in first })
        let tree = ArcTree(items: items)

        let favorites = (main["topAppsContainerIDs"] as? [Any] ?? []).compactMap { $0 as? String }
            .flatMap { tree.links(under: $0) }
            .reduce(into: [ImportedLink]()) { result, link in
                if !result.contains(where: { $0.url == link.url }) { result.append(link) }
            }

        let spaces = objects(in: main["spaces"]).compactMap { space -> ImportedSpace? in
            guard let id = space["id"] as? String else { return nil }
            let containers = containerIDs(space["containerIDs"])
            let info = space["customInfo"] as? [String: Any]
            return ImportedSpace(id: id, name: (space["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Space",
                                 icon: icon(info?["iconType"]),
                                 colorHex: ColorSearch.firstHex(in: info?["windowTheme"]),
                                 pinned: containers["pinned"].map { tree.nodes(under: $0) } ?? [],
                                 today: containers["unpinned"].map { tree.links(under: $0) } ?? [])
        }
        return (spaces, favorites)
    }

    /// The objects of an array that alternates ids and objects (plain arrays of objects work too).
    static func objects(in value: Any?) -> [[String: Any]] {
        (value as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    }

    /// `["pinned", "ID1", "unpinned", "ID2"]` → `["pinned": "ID1", "unpinned": "ID2"]`.
    static func containerIDs(_ value: Any?) -> [String: String] {
        let list = value as? [Any] ?? []
        var result: [String: String] = [:]
        for (index, element) in list.enumerated() where index + 1 < list.count {
            if let key = element as? String, key == "pinned" || key == "unpinned", let id = list[index + 1] as? String {
                result[key] = id
            }
        }
        return result
    }

    /// An emoji icon (`{"emoji_v2": "🚀"}` or `{"emoji": …}`); Arc's built-in symbol icons are skipped.
    static func icon(_ value: Any?) -> String? {
        guard let type = value as? [String: Any] else { return nil }
        for key in ["emoji_v2", "emoji"] {
            if let emoji = type[key] as? String, !emoji.isEmpty, emoji.count <= 2 { return emoji }
        }
        return nil
    }
}

/// Arc's items, linked by `parentID` and ordered by their parent's `childrenIds`.
struct ArcTree {
    let items: [String: [String: Any]]

    func children(of id: String) -> [[String: Any]] {
        guard let parent = items[id] else { return [] }
        if let ids = parent["childrenIds"] as? [String] { return ids.compactMap { items[$0] } }
        return items.values.filter { $0["parentID"] as? String == id }
            .sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
    }

    /// Tabs and folders (Arc "lists"); split views become their tabs.
    func nodes(under id: String, depth: Int = 0) -> [ImportedNode] {
        guard depth < 32 else { return [] }
        return children(of: id).flatMap { item -> [ImportedNode] in
            let data = item["data"] as? [String: Any] ?? [:]
            if let link = link(item) { return [.link(link)] }
            if data["list"] != nil {
                let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Folder"
                return [.folder(title: title, children: nodes(under: item["id"] as? String ?? "", depth: depth + 1))]
            }
            if data["splitView"] != nil { return nodes(under: item["id"] as? String ?? "", depth: depth + 1) }
            return []  // easels, notes and anything unknown
        }
    }

    /// Every tab under a container, flattened (Favorites, Today).
    func links(under id: String) -> [ImportedLink] {
        func flatten(_ nodes: [ImportedNode]) -> [ImportedLink] {
            nodes.flatMap { node -> [ImportedLink] in
                switch node {
                case let .link(link): [link]
                case let .folder(_, children): flatten(children)
                }
            }
        }
        return flatten(nodes(under: id))
    }

    private func link(_ item: [String: Any]) -> ImportedLink? {
        guard let tab = (item["data"] as? [String: Any])?["tab"] as? [String: Any],
              let url = tab["savedURL"] as? String, ImportedLink.isImportable(url) else { return nil }
        // A title the user gave the tab wins over the page's.
        let renamed = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return ImportedLink(url: url, title: renamed ?? tab["savedTitle"] as? String ?? "")
    }
}
