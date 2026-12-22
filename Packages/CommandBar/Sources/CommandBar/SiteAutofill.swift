import Foundation

/// Which site, if any, takes the command bar's top row for a half-typed address.
///
/// This is Firefox's origin autofill, which Zen keeps unchanged: when the text is the start
/// of a site's host, and the site is bookmarked or visited at least as much as the median
/// site in history, the site comes first and Enter opens its root. Sites visited less leave
/// search first, so a word that happens to start a rare site's name still searches.
///
/// Keystone has no bookmarks: Favorites and pinned tabs stand in for them.
enum SiteAutofill {
    struct Site: Equatable {
        /// The host without "www.", as matched against what was typed.
        var host: String
        /// The site's root page, with the scheme and host it was visited at.
        var url: String
        var title: String
        var faviconURL: String?
    }

    /// The site to put first for `query`, or nil to leave search first.
    static func site(for query: String, pool: CandidatePool, now: Date) -> Site? {
        // A space anywhere after the text, a trailing one included, means search (as in Firefox).
        var typed = String(query.drop(while: \.isWhitespace)).lowercased()
        for prefix in ["https://", "http://"] where typed.hasPrefix(prefix) { typed.removeFirst(prefix.count) }
        if typed.hasPrefix("www.") { typed.removeFirst(4) }
        // One host-like token: words, paths and queries go to search or the typed-address row.
        guard !typed.isEmpty, !typed.contains(where: { $0.isWhitespace || "/?#".contains($0) }) else { return nil }
        let index = pool.sites ?? Index(pool: pool, now: now)
        let threshold = index.threshold
        var best: (host: String, stats: Index.Stats)?
        for (host, stats) in index.sites {
            // A host typed in full is the typed-address row's: it opens exactly what was typed.
            guard host.hasPrefix(typed), host != typed else { continue }
            guard stats.isBookmarked || stats.frecency >= threshold else { continue }
            // Highest score wins; ties go to the shorter, then alphabetically first, host.
            if let current = best {
                let better = stats.frecency > current.stats.frecency
                    || (stats.frecency == current.stats.frecency
                        && (host.count, host) < (current.host.count, current.host))
                guard better else { continue }
            }
            best = (host, stats)
        }
        guard let best else { return nil }
        return Site(host: best.host, url: best.stats.rootURL, title: best.stats.rootTitle ?? best.host,
                    faviconURL: best.stats.faviconURL)
    }

    /// Firefox's frecency weight for a visit's age: recent visits count most.
    static func visitWeight(daysAgo: Double) -> Double {
        switch daysAgo {
        case ..<4: 100
        case ..<14: 70
        case ..<31: 50
        case ..<90: 30
        default: 10
        }
    }

    /// Per-site visit scores, from the pages the command bar already loaded.
    struct Index {
        struct Stats {
            var frecency: Double = 0
            var isBookmarked = false
            /// The scheme and host of the site's most visited page ("https://www.example.com").
            var origin = ""
            var originFrecency = -1.0
            /// The root page, when it is a known page itself.
            var root: String?
            var rootTitle: String?
            var faviconURL: String?

            var rootURL: String { root ?? origin + "/" }
        }

        var sites: [String: Stats] = [:]

        init(pool: CandidatePool, now: Date) {
            for entry in pool.history {
                let days = max(0, now.timeIntervalSince(entry.visitedAt) / 86400)
                let score = Double(max(entry.visitCount, 1)) * SiteAutofill.visitWeight(daysAgo: days)
                add(entry.url, title: entry.title, favicon: nil, frecency: score)
            }
            for favorite in pool.favorites {
                add(favorite.url, title: favorite.title, favicon: favorite.faviconURL, bookmarked: true)
            }
            for tab in pool.tabs where tab.isPinned {
                add(tab.url, title: tab.title, favicon: tab.faviconURL, bookmarked: true)
            }
        }

        /// Firefox's autofill threshold: the highest score in the lower half of visited sites.
        var threshold: Double {
            let scores = sites.values.map(\.frecency).filter { $0 > 0 }.sorted()
            guard !scores.isEmpty else { return .infinity }
            return scores[(scores.count + 1) / 2 - 1]
        }

        private mutating func add(_ address: String, title: String, favicon: String?, frecency: Double = 0,
                                  bookmarked: Bool = false) {
            guard let components = URLComponents(string: address),
                  let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let fullHost = components.host?.lowercased(), !fullHost.isEmpty else { return }
            let host = fullHost.hasPrefix("www.") ? String(fullHost.dropFirst(4)) : fullHost
            let port = components.port.map { ":\($0)" } ?? ""
            var stats = sites[host] ?? Stats()
            stats.frecency += frecency
            stats.isBookmarked = stats.isBookmarked || bookmarked
            if frecency > stats.originFrecency {
                stats.origin = "\(scheme)://\(fullHost)\(port)"
                stats.originFrecency = frecency
            }
            let isRoot = ["", "/"].contains(components.path) && components.query == nil && components.fragment == nil
            if isRoot, stats.root == nil {
                stats.root = address
                stats.rootTitle = title.isEmpty ? nil : title
            }
            if stats.faviconURL == nil { stats.faviconURL = favicon }
            sites[host] = stats
        }
    }
}
