import BrowserCore
import Foundation

/// What to bring across from a `BrowserImport`.
public struct ImportChoices: Equatable, Sendable {
    public enum BookmarksTarget: Hashable, Sendable {
        case skip
        /// A Keystone space that already exists.
        case existing(SpaceID)
        /// A space being imported, by its source id.
        case imported(String)
    }

    /// Source ids of the spaces to import.
    public var spaces: Set<String>
    public var favorites = true
    /// Unpinned tabs go to Today.
    public var openTabs = true
    public var bookmarks: BookmarksTarget = .skip
    public var history = true

    public init(spaces: Set<String>, favorites: Bool = true, openTabs: Bool = true, bookmarks: BookmarksTarget = .skip,
                history: Bool = true) {
        self.spaces = spaces
        self.favorites = favorites
        self.openTabs = openTabs
        self.bookmarks = bookmarks
        self.history = history
    }

    /// Everything, with bookmarks into the first imported space (or skipped when there is none).
    public static func all(_ plan: BrowserImport) -> ImportChoices {
        ImportChoices(spaces: Set(plan.spaces.map(\.id)),
                      bookmarks: plan.bookmarks.isEmpty ? .skip : plan.spaces.first.map { .imported($0.id) } ?? .skip)
    }
}

/// What an import changed.
public struct ImportSummary: Equatable, Sendable {
    /// Where one imported space's tabs went, so the summary can say so.
    public struct SpaceResult: Equatable, Sendable {
        public var id: SpaceID
        public var name: String
        public var isNew: Bool
        public var pinned = 0
        public var open = 0
        public var folders = 0

        public var description: String {
            var parts: [String] = []
            if pinned > 0 { parts.append("\(pinned) pinned") }
            if folders > 0 { parts.append("\(folders) folder\(folders == 1 ? "" : "s")") }
            if open > 0 { parts.append("\(open) open") }
            let counts = parts.isEmpty ? "nothing new" : parts.joined(separator: ", ")
            return "\(name)\(isNew ? " (new space)" : ""): \(counts)"
        }
    }

    public var spacesCreated = 0
    public var spacesMerged = 0
    public var tabs = 0
    public var folders = 0
    public var favorites = 0
    public var bookmarks = 0
    public var historyAdded = 0
    /// Each imported space, in import order.
    public var spaces: [SpaceResult] = []

    public init() {}

    /// The space to show after importing: the first one that received tabs.
    public var spaceToShow: SpaceID? {
        spaces.first { $0.pinned + $0.open + $0.folders > 0 }?.id
    }

    public var description: String {
        var parts: [String] = []
        if spacesCreated > 0 { parts.append("\(spacesCreated) new space\(spacesCreated == 1 ? "" : "s")") }
        if spacesMerged > 0 { parts.append("\(spacesMerged) space\(spacesMerged == 1 ? "" : "s") matched by name") }
        parts.append("\(tabs) tab\(tabs == 1 ? "" : "s")")
        if folders > 0 { parts.append("\(folders) folder\(folders == 1 ? "" : "s")") }
        if favorites > 0 { parts.append("\(favorites) favorite\(favorites == 1 ? "" : "s")") }
        if bookmarks > 0 { parts.append("\(bookmarks) bookmark\(bookmarks == 1 ? "" : "s")") }
        if historyAdded > 0 { parts.append("\(historyAdded) history entr\(historyAdded == 1 ? "y" : "ies")") }
        return parts.joined(separator: ", ")
    }
}

/// Writes an import into Keystone. Importing again works like a one-way sync:
/// spaces are matched by name, folders by title, and pages already there
/// (by URL) are skipped, so only what is new comes across.
public struct ImportWriter: Sendable {
    /// The Spaces feature's setting of space colours (space id → "#RRGGBB").
    static let spaceColorsKey = "spaces.colors"

    let store: BrowserStore
    let now: @Sendable () -> Date

    public init(store: BrowserStore, now: @escaping @Sendable () -> Date = Date.init) {
        self.store = store
        self.now = now
    }

    public func write(_ plan: BrowserImport, choices: ImportChoices) async throws -> ImportSummary {
        var summary = ImportSummary()
        let importedSpaces = try await writeSpaces(plan.spaces.filter { choices.spaces.contains($0.id) },
                                                   openTabs: choices.openTabs, summary: &summary)
        if choices.favorites {
            var known = Set(try await store.favorites().map(\.url))
            for link in plan.favorites where known.insert(link.url).inserted {
                try await store.addFavorite(url: link.url, title: link.title, faviconURL: link.faviconURL)
                summary.favorites += 1
            }
        }

        let bookmarksSpace: SpaceID? = switch choices.bookmarks {
        case .skip: nil
        case let .existing(id): id
        case let .imported(source): importedSpaces[source]
        }
        if let bookmarksSpace, !plan.bookmarks.isEmpty {
            let folder = ImportedNode.folder(title: "\(plan.kind.name) Bookmarks", children: plan.bookmarks)
            var counts = ImportSummary()
            try await addPinned([folder], to: bookmarksSpace, summary: &counts)
            summary.bookmarks = counts.tabs
            summary.folders += counts.folders
        }

        if choices.history, !plan.history.isEmpty {
            let profiles = Set(try await store.spaces().map(\.profileID))
            summary.historyAdded = try await importHistory(plan.history, into: Array(profiles))
        }
        return summary
    }

    // MARK: Spaces

    /// Creates the spaces not already here (matched by name) and fills them; returns source id → space.
    private func writeSpaces(_ spaces: [ImportedSpace], openTabs: Bool,
                             summary: inout ImportSummary) async throws -> [String: SpaceID] {
        var result: [String: SpaceID] = [:]
        var colors = (try? await store.setting(Self.spaceColorsKey, as: [String: String].self)) ?? [:]
        var existing = try await store.spaces()
        var colorsChanged = false
        for space in spaces {
            let id: SpaceID
            let isNew: Bool
            if let match = existing.first(where: { $0.name.localizedCaseInsensitiveCompare(space.name) == .orderedSame }) {
                id = match.id
                isNew = false
                summary.spacesMerged += 1
                // A space made here (the first "Home") has no colour yet: take the import's.
                if colors[id.rawValue] == nil, let hex = space.colorHex {
                    colors[id.rawValue] = hex
                    colorsChanged = true
                }
            } else {
                let created = try await store.createSpace(name: space.name, icon: space.icon)
                existing.append(created)
                id = created.id
                isNew = true
                summary.spacesCreated += 1
                if let hex = space.colorHex { colors[id.rawValue] = hex }
            }
            result[space.id] = id
            var report = ImportSummary.SpaceResult(id: id, name: space.name, isNew: isNew)
            let before = (tabs: summary.tabs, folders: summary.folders)
            try await addPinned(space.pinned, to: id, summary: &summary)
            report.pinned = summary.tabs - before.tabs
            report.folders = summary.folders - before.folders
            if openTabs {
                let pinnedTotal = summary.tabs
                try await addToday(space.today, to: id, summary: &summary)
                report.open = summary.tabs - pinnedTotal
            }
            summary.spaces.append(report)
        }
        if summary.spacesCreated > 0 || colorsChanged { try await store.setSetting(Self.spaceColorsKey, to: colors) }
        return result
    }

    // MARK: Sidebar

    /// Where pinned items go, and what is already there.
    private struct PinnedTarget {
        let space: SpaceID
        let existingFolders: [SidebarItem]
        var knownURLs: Set<String>
    }

    private func addPinned(_ nodes: [ImportedNode], to space: SpaceID, summary: inout ImportSummary) async throws {
        let items = try await store.items(in: space).filter { $0.section == .pinned }
        var target = PinnedTarget(space: space, existingFolders: items.filter { $0.kind == .folder },
                                  knownURLs: Set(items.compactMap { $0.pinnedURL ?? $0.currentURL }))
        try await add(nodes, parent: nil, target: &target, summary: &summary)
    }

    private func add(_ nodes: [ImportedNode], parent: SidebarItemID?, target: inout PinnedTarget,
                     summary: inout ImportSummary) async throws {
        for node in nodes {
            switch node {
            case let .link(link):
                guard target.knownURLs.insert(link.url).inserted else { continue }
                _ = try await store.insertItem(SidebarItem(spaceID: target.space, parentID: parent, kind: .tab,
                                                           section: .pinned, pinnedURL: link.url, currentURL: link.url,
                                                           title: link.title, faviconURL: link.faviconURL, sortKey: "",
                                                           createdAt: now()),
                                               placement: .bottom)
                summary.tabs += 1
            case let .folder(title, children):
                let folderID: SidebarItemID
                if let match = target.existingFolders.first(where: { $0.parentID == parent && $0.title == title }) {
                    folderID = match.id
                } else {
                    folderID = try await store.createFolder(in: target.space, title: title, section: .pinned, parent: parent).id
                    summary.folders += 1
                }
                try await add(children, parent: folderID, target: &target, summary: &summary)
            }
        }
    }

    private func addToday(_ links: [ImportedLink], to space: SpaceID, summary: inout ImportSummary) async throws {
        var known = Set(try await store.items(in: space).compactMap { $0.currentURL ?? $0.pinnedURL })
        let date = now()  // fresh, so auto-archive gives them the usual time
        for link in links where known.insert(link.url).inserted {
            _ = try await store.insertItem(SidebarItem(spaceID: space, kind: .tab, section: .today, currentURL: link.url,
                                                       title: link.title, faviconURL: link.faviconURL, sortKey: "",
                                                       lastActiveAt: date, createdAt: date),
                                           placement: .bottom)
            summary.tabs += 1
        }
    }

    // MARK: History

    /// History goes into every profile used by a space, so it is found from any space.
    private func importHistory(_ visits: [ImportedVisit], into profiles: [ProfileID]) async throws -> Int {
        var added = 0
        for profile in profiles {
            let entries = visits.map {
                HistoryEntry(profileID: profile, url: $0.url, title: $0.title, visitedAt: $0.visitedAt, visitCount: $0.visitCount)
            }
            added = max(added, try await store.importHistory(entries))
        }
        return added
    }
}
