import Foundation

/// How well a query matches some text.
enum MatchQuality: Int, Comparable, Sendable {
    case fuzzy = 1
    case word = 2
    case prefix = 3

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Matching and scoring for command bar results. Pure, so it is unit-tested.
enum Ranking {
    /// Prefix of the whole text > prefix of a word > letters in order.
    static func match(_ query: String, in text: String) -> MatchQuality? {
        let needle = query.lowercased().trimmingCharacters(in: .whitespaces)
        let haystack = text.lowercased()
        guard !needle.isEmpty, !haystack.isEmpty else { return nil }
        if haystack.hasPrefix(needle) { return .prefix }
        let separators = CharacterSet.alphanumerics.inverted
        let words = haystack.components(separatedBy: separators).filter { !$0.isEmpty }
        if words.contains(where: { $0.hasPrefix(needle) }) { return .word }
        if haystack.contains(needle) { return .word }
        var remainder = Substring(needle.filter { !$0.isWhitespace })
        for character in haystack where character == remainder.first {
            remainder = remainder.dropFirst()
            if remainder.isEmpty { return .fuzzy }
        }
        return nil
    }

    /// A URL as people type it: no scheme, no "www.", no trailing slash.
    static func typedForm(of url: String) -> String {
        var text = url
        for prefix in ["https://", "http://"] where text.lowercased().hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.lowercased().hasPrefix("www.") { text.removeFirst(4) }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// True when `query`, typed as an address, is the start of `url`'s typed form
    /// (case-insensitive; scheme, "www." and a trailing "/" are ignored on both sides).
    /// This is the only match that may autocomplete the command bar's address row.
    static func isAddressPrefix(_ query: String, of url: String) -> Bool {
        let typed = typedForm(of: query.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
        guard !typed.isEmpty, !typed.contains(where: \.isWhitespace) else { return false }
        return typedForm(of: url).lowercased().hasPrefix(typed)
    }

    /// `url` without the "/" that stands for a bare host's root: "https://a.com/" is "https://a.com".
    /// Slashes after a path are kept, because "/a" and "/a/" can be different pages.
    static func withoutRootSlash(_ url: String) -> String {
        guard url.hasSuffix("/"), let components = URLComponents(string: url),
              components.host?.isEmpty == false, components.path == "/",
              components.query == nil, components.fragment == nil else { return url }
        return String(url.dropLast())
    }

    /// Best match of `query` against a page's URL (typed form) and title.
    /// URL matches count fully; title matches one step lower, so a site
    /// whose address starts with the query beats one that only mentions it.
    static func pageMatch(_ query: String, url: String, title: String) -> (quality: MatchQuality, onURL: Bool)? {
        // The query is normalized like the address, so "https://git" or "www.git" still finds github.com.
        let onURL = match(typedForm(of: query), in: typedForm(of: url))
        let onTitle = match(query, in: title)
        switch (onURL, onTitle) {
        case let (url?, title?):
            return url >= title ? (url, true) : (title, false)
        case let (url?, nil):
            return (url, true)
        case let (nil, title?):
            return (title, false)
        case (nil, nil):
            return nil
        }
    }

    /// Added to a current-space tab's score: more than URL-vs-title or recency, less than a
    /// step in match quality (and it never lifts a fuzzy match to the 2000 autocomplete bar).
    static let currentSpaceBonus: Double = 400

    /// Score for ranking within a group: match quality first, then visits and recency.
    static func score(_ quality: MatchQuality, onURL: Bool, visitCount: Int = 0, lastVisit: Date? = nil,
                      now: Date = Date()) -> Double {
        var score = Double(quality.rawValue) * 1000 + (onURL ? 300 : 0)
        score += min(Double(visitCount), 50) * 6
        if let lastVisit {
            let days = max(0, now.timeIntervalSince(lastVisit) / 86400)
            score += max(0, 200 - days * 10)
        }
        return score
    }
}
