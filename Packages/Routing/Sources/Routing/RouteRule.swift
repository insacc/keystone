import BrowserCore
import Foundation

/// An Air Traffic Control rule, stored as the payload of a `routing_rules` row
/// (the row's sort key is the rule's order).
struct RouteRule: Codable, Equatable, Sendable, Identifiable {
    enum Match: String, Codable, Sendable, CaseIterable {
        /// The host is the pattern or one of its subdomains ("figma.com" matches "www.figma.com").
        case domain
        /// The full URL contains the pattern (case-insensitive).
        case urlContains
        /// The full URL matches a regular expression (case-insensitive).
        case regex

        var title: String {
            switch self {
            case .domain: "Domain is"
            case .urlContains: "URL contains"
            case .regex: "URL matches regex"
            }
        }
    }

    enum OpenIn: String, Codable, Sendable, CaseIterable {
        case tab
        /// Saved rules name the Quick Window by its old name, Little Arc.
        case quickWindow = "littleArc"
    }

    var id = RoutingRuleID()
    var match: Match
    var pattern: String
    var space: SpaceID
    var openIn: OpenIn = .tab
    var enabled = true

    enum CodingKeys: String, CodingKey {
        case match, pattern, space, openIn, enabled
    }

    init(match: Match, pattern: String, space: SpaceID, openIn: OpenIn = .tab, enabled: Bool = true) {
        self.match = match
        self.pattern = pattern
        self.space = space
        self.openIn = openIn
        self.enabled = enabled
    }

    /// The rule in a stored row (nil when the payload is not a rule).
    static func decode(_ row: RoutingRule) -> RouteRule? {
        guard let data = row.payload.rawValue.data(using: .utf8),
              var rule = try? JSONDecoder().decode(RouteRule.self, from: data) else { return nil }
        rule.id = row.id
        return rule
    }

    var payload: JSONText? { try? JSONText(self) }

    // MARK: Matching

    func matches(_ url: URL) -> Bool {
        let pattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !pattern.isEmpty else { return false }
        switch match {
        case .domain:
            guard let host = Self.host(url.host()), let wanted = Self.host(Self.domainPart(of: pattern)) else { return false }
            return host == wanted || host.hasSuffix("." + wanted)
        case .urlContains:
            return url.absoluteString.range(of: pattern, options: .caseInsensitive) != nil
        case .regex:
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return false }
            let text = url.absoluteString
            return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    /// Whether the pattern can match anything (a regex that compiles).
    var isValid: Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if match == .regex { return (try? NSRegularExpression(pattern: trimmed)) != nil }
        return true
    }

    /// "https://www.Figma.com/files" → "www.figma.com"; a bare domain stays itself.
    static func domainPart(of pattern: String) -> String {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://"), let host = URL(string: trimmed)?.host() { return host }
        return String(trimmed.split(separator: "/").first ?? "")
    }

    static func host(_ host: String?) -> String? {
        guard let host = host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// The ordered rule list.
enum RuleMatcher {
    /// The first enabled rule (in order) that matches and whose space exists.
    static func firstMatch(_ rules: [RouteRule], for url: URL, spaces: Set<SpaceID>) -> RouteRule? {
        rules.first { spaces.contains($0.space) && $0.matches(url) }
    }
}
