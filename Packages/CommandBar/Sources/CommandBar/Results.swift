import AppShell
import BrowserCore
import Foundation

/// One row of the command bar.
struct CommandBarResult: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Open a URL (typed, or the best match autocompleted).
        case open(URL)
        /// Search the configured engine.
        case search(String)
        case switchToTab(SidebarItemID)
        /// A pinned tab or a favorite (opens or activates).
        case pinned(SidebarItemID)
        case favorite(URL)
        case history(URL)
        case command(String)
        case suggestion(String)
    }

    enum Group: Int, Comparable, CaseIterable {
        case top, tabs, pinned, history, commands, suggestions

        var title: String? {
            switch self {
            case .top: nil
            case .tabs: "Switch to Tab"
            case .pinned: "Pinned and Favorites"
            case .history: "History"
            case .commands: "Commands"
            case .suggestions: "Suggestions"
            }
        }

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var id: String
    var kind: Kind
    var group: Group
    var title: String
    var subtitle: String
    var icon: String
    var score: Double
    /// The URL Tab autocompletes to, if any.
    var completion: String?
}

/// What the command bar searches, captured when it opens.
struct CandidatePool {
    struct Tab {
        var id: SidebarItemID
        var title: String
        var url: String
        var spaceName: String
        var isPinned: Bool
        var isOpen: Bool
        var lastActive: Date?
    }

    struct CommandInfo {
        var id: String
        var title: String
        var keywords: [String]
        var shortcut: String?
    }

    var tabs: [Tab] = []
    var favorites: [Favorite] = []
    var history: [HistoryEntry] = []
    var commands: [CommandInfo] = []
}

/// Builds the grouped, ranked result list for a query.
enum ResultBuilder {
    static let limits: [CommandBarResult.Group: Int] = [.tabs: 5, .pinned: 4, .history: 6, .commands: 4, .suggestions: 4]

    static func results(for query: String, pool: CandidatePool, suggestions: [String] = [],
                        searchTemplate: String = AddressInput.defaultSearchTemplate,
                        now: Date = Date()) -> [CommandBarResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return recentTabs(pool) }
        var rows: [CommandBarResult] = []
        rows += tabRows(trimmed, pool, now: now)
        rows += favoriteRows(trimmed, pool)
        let shownURLs = Set(rows.compactMap(\.completion).map(Ranking.typedForm))
        rows += historyRows(trimmed, pool, excluding: shownURLs, now: now)
        rows += commandRows(trimmed, pool)
        rows += suggestions.filter { $0.lowercased() != trimmed.lowercased() }.enumerated().map { index, text in
            CommandBarResult(id: "suggest:\(text)", kind: .suggestion(text), group: .suggestions, title: text,
                             subtitle: "", icon: "magnifyingglass", score: Double(100 - index))
        }
        var grouped: [CommandBarResult] = []
        for group in CommandBarResult.Group.allCases where group != .top {
            let members = rows.filter { $0.group == group }.sorted { $0.score > $1.score }
            grouped += members.prefix(limits[group] ?? 5)
        }
        return [topRow(trimmed, candidates: grouped, searchTemplate: searchTemplate)] + grouped
    }

    /// "Go to" the best address match (autocomplete), else the typed URL, else "Search for".
    static func topRow(_ query: String, candidates: [CommandBarResult], searchTemplate: String) -> CommandBarResult {
        let best = candidates.filter { $0.completion != nil && $0.score >= 2000 }.max { $0.score < $1.score }
        if let best, let completion = best.completion, let url = URL(string: completion),
           Ranking.match(query, in: Ranking.typedForm(of: completion)) != nil {
            return CommandBarResult(id: "top", kind: .open(url), group: .top, title: Ranking.typedForm(of: completion),
                                    subtitle: best.title, icon: "arrow.right.circle", score: .infinity,
                                    completion: completion)
        }
        if let url = AddressInput.url(for: query, searchTemplate: searchTemplate),
           url != AddressInput.searchURL(query, template: searchTemplate) {
            return CommandBarResult(id: "top", kind: .open(url), group: .top, title: "Go to \(query)",
                                    subtitle: url.absoluteString, icon: "globe", score: .infinity,
                                    completion: url.absoluteString)
        }
        return CommandBarResult(id: "top", kind: .search(query), group: .top, title: "Search for \u{201C}\(query)\u{201D}",
                                subtitle: "", icon: "magnifyingglass", score: .infinity)
    }

    private static func recentTabs(_ pool: CandidatePool) -> [CommandBarResult] {
        pool.tabs.filter { !$0.isPinned }
            .sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
            .prefix(6)
            .map { tab in
                CommandBarResult(id: "tab:\(tab.id)", kind: .switchToTab(tab.id), group: .tabs, title: tab.title,
                                 subtitle: subtitle(tab), icon: "square.on.square", score: 0, completion: tab.url)
            }
    }

    private static func tabRows(_ query: String, _ pool: CandidatePool, now: Date) -> [CommandBarResult] {
        pool.tabs.compactMap { tab in
            guard let match = Ranking.pageMatch(query, url: tab.url, title: tab.title) else { return nil }
            let score = Ranking.score(match.quality, onURL: match.onURL, lastVisit: tab.lastActive, now: now)
            let open = tab.isOpen || !tab.isPinned
            return CommandBarResult(id: "tab:\(tab.id)", kind: open ? .switchToTab(tab.id) : .pinned(tab.id),
                                    group: open ? .tabs : .pinned, title: tab.title, subtitle: subtitle(tab),
                                    icon: open ? "square.on.square" : "pin", score: score, completion: tab.url)
        }
    }

    private static func favoriteRows(_ query: String, _ pool: CandidatePool) -> [CommandBarResult] {
        pool.favorites.compactMap { favorite in
            guard let url = URL(string: favorite.url),
                  let match = Ranking.pageMatch(query, url: favorite.url, title: favorite.title) else { return nil }
            return CommandBarResult(id: "fav:\(favorite.id)", kind: .favorite(url), group: .pinned,
                                    title: favorite.title, subtitle: Ranking.typedForm(of: favorite.url), icon: "star",
                                    score: Ranking.score(match.quality, onURL: match.onURL) + 150,
                                    completion: favorite.url)
        }
    }

    private static func historyRows(_ query: String, _ pool: CandidatePool, excluding: Set<String>,
                                    now: Date) -> [CommandBarResult] {
        pool.history.compactMap { entry in
            guard !excluding.contains(Ranking.typedForm(of: entry.url)), let url = URL(string: entry.url),
                  let match = Ranking.pageMatch(query, url: entry.url, title: entry.title) else { return nil }
            return CommandBarResult(id: "history:\(entry.url)", kind: .history(url), group: .history,
                                    title: entry.title.isEmpty ? Ranking.typedForm(of: entry.url) : entry.title,
                                    subtitle: Ranking.typedForm(of: entry.url), icon: "clock",
                                    score: Ranking.score(match.quality, onURL: match.onURL, visitCount: entry.visitCount,
                                                         lastVisit: entry.visitedAt, now: now),
                                    completion: entry.url)
        }
    }

    private static func commandRows(_ query: String, _ pool: CandidatePool) -> [CommandBarResult] {
        pool.commands.compactMap { command in
            let qualities = ([command.title] + command.keywords).compactMap { Ranking.match(query, in: $0) }
            guard let best = qualities.max() else { return nil }
            return CommandBarResult(id: "cmd:\(command.id)", kind: .command(command.id), group: .commands,
                                    title: command.title, subtitle: command.shortcut ?? "", icon: "command",
                                    score: Ranking.score(best, onURL: false))
        }
    }

    private static func subtitle(_ tab: CandidatePool.Tab) -> String {
        "\(Ranking.typedForm(of: tab.url)) · \(tab.spaceName)"
    }
}
