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
        /// A feature's result ("providerID/itemID"), from FeatureRegistry.commandBarProviders.
        case provided(String)
    }

    enum Group: Int, Comparable, CaseIterable {
        case top, tabs, pinned, history, provided, commands, suggestions

        var title: String? {
            switch self {
            case .top: nil
            case .tabs: "Switch to Tab"
            case .pinned: "Pinned and Favorites"
            case .history: "History"
            case .provided: nil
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
    /// Heading for provided results (the provider's title); others use their group's.
    var section: String?
    /// The web page a result stands for: its row shows the site's favicon instead of `icon`.
    var pageURL: String?
    /// The page's stored favicon, if known (else the site's /favicon.ico is tried).
    var faviconURL: String?

    var heading: String? { section ?? group.title }

    /// The URL that Tab or → puts in the field, if the row stands for one.
    var address: String? {
        if let completion { return completion }
        // Provided rows may carry free text here (a note's body), so accept only real web URLs.
        guard let pageURL, !pageURL.contains(where: \.isWhitespace),
              let scheme = URL(string: pageURL)?.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else { return nil }
        return pageURL
    }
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
        /// In the window's current space: ranks above other spaces' tabs, like Arc.
        var inCurrentSpace = false
        var faviconURL: String?
    }

    struct CommandInfo {
        var id: String
        var title: String
        var keywords: [String]
        var shortcut: String?
    }

    struct Provided {
        var id: String
        var title: String
        var limit: Int
        var items: [CommandBarItem]
    }

    var tabs: [Tab] = []
    var favorites: [Favorite] = []
    var history: [HistoryEntry] = []
    var commands: [CommandInfo] = []
    /// Feature-provided results, in provider order.
    var provided: [Provided] = []
    /// Per-site visit scores for autofill, built once when the bar opens (else on each query).
    var sites: SiteAutofill.Index?

    func providedItem(_ key: String) -> CommandBarItem? {
        for provider in provided {
            if let item = provider.items.first(where: { "\(provider.id)/\($0.id)" == key }) { return item }
        }
        return nil
    }
}

/// Builds the grouped, ranked result list for a query.
enum ResultBuilder {
    static let limits: [CommandBarResult.Group: Int] = [.tabs: 5, .pinned: 4, .history: 6, .commands: 4, .suggestions: 4]

    static func results(for query: String, pool: CandidatePool, suggestions: [String] = [],
                        searchTemplate: String = AddressInput.defaultSearchTemplate, accepted: String? = nil,
                        now: Date = Date()) -> [CommandBarResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return recentTabs(pool) }
        var rows: [CommandBarResult] = []
        rows += tabRows(trimmed, pool, now: now)
        rows += favoriteRows(trimmed, pool)
        // Untrimmed: a trailing space turns autofill off.
        let site = accepted == nil ? SiteAutofill.site(for: query, pool: pool, now: now) : nil
        // The autofilled site is the top row: History does not list it again.
        let shownURLs = Set((rows.compactMap(\.completion) + [site?.url].compactMap { $0 }).map(Ranking.typedForm))
        rows += historyRows(trimmed, pool, excluding: shownURLs, now: now)
        rows += commandRows(trimmed, pool)
        rows += suggestions.filter { $0.lowercased() != trimmed.lowercased() }.enumerated().map { index, text in
            CommandBarResult(id: "suggest:\(text)", kind: .suggestion(text), group: .suggestions, title: text,
                             subtitle: "", icon: "magnifyingglass", score: Double(100 - index))
        }
        var grouped: [CommandBarResult] = []
        for group in CommandBarResult.Group.allCases where group != .top {
            if group == .provided {
                grouped += providedRows(trimmed, pool, now: now)
                continue
            }
            let members = rows.filter { $0.group == group }.sorted { $0.score > $1.score }
            grouped += members.prefix(limits[group] ?? 5)
        }
        // Every candidate, not just the capped groups: a known page beyond a group's cap still counts.
        let acceptedAddress = accepted.flatMap { acceptedRow($0, candidates: grouped + rows) }
        let autofilled = acceptedAddress == nil ? site.flatMap(siteRow) : nil
        let address = acceptedAddress ?? autofilled
            ?? addressRow(trimmed, candidates: rows, searchTemplate: searchTemplate)
        let search = searchRow(trimmed, completion: address?.completion, searchTemplate: searchTemplate)
        // Search comes first unless the text is an address: typed, accepted with Tab or →, or the
        // start of a site visited often enough to autofill (as in Firefox and Zen).
        let isAddress = acceptedAddress != nil || autofilled != nil
            || typedURL(trimmed, searchTemplate: searchTemplate) != nil
        let top = isAddress ? [address, search] : [search, address]
        return top.compactMap { $0 } + grouped
    }

    /// The top row for a site autofilled from a half-typed host: opens the site's root.
    private static func siteRow(_ site: SiteAutofill.Site) -> CommandBarResult? {
        guard let url = URL(string: site.url) else { return nil }
        return CommandBarResult(id: "top", kind: .open(url), group: .top, title: Ranking.typedForm(of: site.url),
                                subtitle: site.title, icon: "arrow.right.circle", score: .infinity,
                                completion: site.url, pageURL: site.url, faviconURL: site.faviconURL)
    }

    /// The address row after Tab or →: exactly the accepted URL, whatever else ranks higher.
    private static func acceptedRow(_ address: String, candidates: [CommandBarResult]) -> CommandBarResult? {
        guard let url = URL(string: address) else { return nil }
        let source = candidates.first { $0.address == address }
        return CommandBarResult(id: "top", kind: .open(url), group: .top, title: Ranking.typedForm(of: address),
                                subtitle: source?.title ?? "", icon: "arrow.right.circle", score: .infinity,
                                completion: address, pageURL: address, faviconURL: source?.faviconURL)
    }

    /// The URL `query` spells out, or nil when it is search text.
    private static func typedURL(_ query: String, searchTemplate: String) -> URL? {
        guard let url = AddressInput.url(for: query, searchTemplate: searchTemplate),
              url != AddressInput.searchURL(query, template: searchTemplate) else { return nil }
        return url
    }

    /// The typed URL or domain when its host is complete, else a known address that starts with
    /// exactly what was typed (autocomplete), else the typed URL, else nothing.
    private static func addressRow(_ query: String, candidates: [CommandBarResult],
                                   searchTemplate: String) -> CommandBarResult? {
        // Only an address that starts with exactly what was typed may autocomplete the address row.
        let best = candidates
            .filter { $0.completion.map { Ranking.isAddressPrefix(query, of: $0) } ?? false }
            .max { $0.score < $1.score }
        let typedURL = typedURL(query, searchTemplate: searchTemplate)
        // A typed address whose host is already known is complete: Enter opens exactly it, never a
        // deeper page under it. A half-typed host ("https://git", "www.git") still autocompletes.
        if let typedURL, best == nil || hasKnownHost(typedURL, in: candidates) {
            let known = knownPage(for: query, typedURL: typedURL, in: candidates)
            let url = known?.completion.flatMap { URL(string: $0) } ?? typedURL
            // Tab still completes to the best known page, as it does for partial input.
            return CommandBarResult(id: "top", kind: .open(url), group: .top, title: "Go to \(query)",
                                    subtitle: url.absoluteString, icon: "globe", score: .infinity,
                                    completion: best?.completion ?? url.absoluteString,
                                    pageURL: known?.completion, faviconURL: known?.faviconURL)
        }
        guard let best, let completion = best.completion, let url = URL(string: completion) else { return nil }
        return CommandBarResult(id: "top", kind: .open(url), group: .top, title: Ranking.typedForm(of: completion),
                                subtitle: best.title, icon: "arrow.right.circle", score: .infinity,
                                completion: completion, pageURL: completion, faviconURL: best.faviconURL)
    }

    /// Searches the configured engine. `completion` is the address row's, so Tab still
    /// completes to the best match while this row is selected.
    private static func searchRow(_ query: String, completion: String?, searchTemplate: String) -> CommandBarResult {
        let quoted = "\u{201C}\(query)\u{201D}"
        let title = SearchEngineName.name(searchTemplate: searchTemplate).map { "Search \(quoted) with \($0)" }
            ?? "Search for \(quoted)"
        return CommandBarResult(id: "search", kind: .search(query), group: .top, title: title,
                                subtitle: "", icon: "magnifyingglass", score: .infinity, completion: completion)
    }

    /// True when some known page is on `url`'s host ("www." ignored), so the host was typed in full.
    private static func hasKnownHost(_ url: URL, in candidates: [CommandBarResult]) -> Bool {
        guard let host = bareHost(url) else { return false }
        return candidates.contains { candidate in
            candidate.completion.flatMap { URL(string: $0) }.flatMap(bareHost) == host
        }
    }

    private static func bareHost(_ url: URL) -> String? {
        guard var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// The known page at exactly the typed address. Without a typed scheme it supplies
    /// the right one (http-only sites); either way it supplies the favicon.
    private static func knownPage(for query: String, typedURL: URL,
                                  in candidates: [CommandBarResult]) -> CommandBarResult? {
        let hasScheme = ["https://", "http://"].contains { query.lowercased().hasPrefix($0) }
        let addresses = (hasScheme ? [typedURL.absoluteString] : ["https://", "http://"].map { $0 + query })
            .map(Ranking.withoutRootSlash)
        return candidates
            .filter { candidate in
                candidate.completion.map { addresses.contains(Ranking.withoutRootSlash($0)) } ?? false
            }
            .max { $0.score < $1.score }
    }

    private static func recentTabs(_ pool: CandidatePool) -> [CommandBarResult] {
        pool.tabs.filter { !$0.isPinned }
            .sorted {
                if $0.inCurrentSpace != $1.inCurrentSpace { return $0.inCurrentSpace }
                return ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast)
            }
            .prefix(6)
            .map { tab in
                CommandBarResult(id: "tab:\(tab.id)", kind: .switchToTab(tab.id), group: .tabs, title: tab.title,
                                 subtitle: subtitle(tab), icon: "square.on.square", score: 0, completion: tab.url,
                                 pageURL: tab.url, faviconURL: tab.faviconURL)
            }
    }

    private static func tabRows(_ query: String, _ pool: CandidatePool, now: Date) -> [CommandBarResult] {
        pool.tabs.compactMap { tab in
            guard let match = Ranking.pageMatch(query, url: tab.url, title: tab.title) else { return nil }
            // The current space's tabs outrank other spaces' unless the match is clearly worse.
            let score = Ranking.score(match.quality, onURL: match.onURL, lastVisit: tab.lastActive, now: now)
                + (tab.inCurrentSpace ? Ranking.currentSpaceBonus : 0)
            let open = tab.isOpen || !tab.isPinned
            return CommandBarResult(id: "tab:\(tab.id)", kind: open ? .switchToTab(tab.id) : .pinned(tab.id),
                                    group: open ? .tabs : .pinned, title: tab.title, subtitle: subtitle(tab),
                                    icon: open ? "square.on.square" : "pin", score: score, completion: tab.url,
                                    pageURL: tab.url, faviconURL: tab.faviconURL)
        }
    }

    private static func favoriteRows(_ query: String, _ pool: CandidatePool) -> [CommandBarResult] {
        pool.favorites.compactMap { favorite in
            guard let url = URL(string: favorite.url),
                  let match = Ranking.pageMatch(query, url: favorite.url, title: favorite.title) else { return nil }
            return CommandBarResult(id: "fav:\(favorite.id)", kind: .favorite(url), group: .pinned,
                                    title: favorite.title, subtitle: Ranking.typedForm(of: favorite.url), icon: "star",
                                    score: Ranking.score(match.quality, onURL: match.onURL) + 150,
                                    completion: favorite.url, pageURL: favorite.url, faviconURL: favorite.faviconURL)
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
                                    completion: entry.url, pageURL: entry.url)
        }
    }

    /// Each provider's matches under its own heading, best first, up to its limit.
    private static func providedRows(_ query: String, _ pool: CandidatePool, now: Date) -> [CommandBarResult] {
        pool.provided.flatMap { provider in
            provider.items.compactMap { item -> CommandBarResult? in
                guard let match = Ranking.pageMatch(query, url: item.url ?? "", title: item.title) else { return nil }
                return CommandBarResult(id: "provided:\(provider.id)/\(item.id)", kind: .provided("\(provider.id)/\(item.id)"),
                                        group: .provided, title: item.title,
                                        subtitle: item.subtitle.isEmpty ? Ranking.typedForm(of: item.url ?? "") : item.subtitle,
                                        icon: item.icon,
                                        score: Ranking.score(match.quality, onURL: match.onURL, lastVisit: item.date, now: now),
                                        section: provider.title, pageURL: item.url)
            }
            .sorted { $0.score > $1.score }
            .prefix(provider.limit)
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
