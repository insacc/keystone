import AppShell
import BrowserCore
import Foundation

/// "Open external links in": the user's default for links from other apps.
enum ExternalLinkTarget: Codable, Equatable, Sendable, Hashable {
    case littleArc
    case currentSpace
    case space(SpaceID)

    static let settingKey = "links.externalTarget"

    var destination: ExternalLinkDestination {
        switch self {
        case .littleArc: .littleArc
        case .currentSpace: .currentSpace
        case .space(let id): .space(id)
        }
    }
}

enum PeekSettings {
    static let enabledKey = "peek.enabled"
}

/// When a link click becomes a Peek instead of a navigation.
enum PeekPolicy {
    /// Peek only for clicks (not redirects or scripts) from a pinned tab or a
    /// Favorite to another site.
    nonisolated static func shouldPeek(from current: URL?, to target: URL, userGesture: Bool, isRedirect: Bool,
                                       isPinnedOrFavorite: Bool) -> Bool {
        guard isPinnedOrFavorite, userGesture, !isRedirect, ["http", "https"].contains(target.scheme ?? ""),
              let origin = site(current), let destination = site(target) else { return false }
        return origin != destination
    }

    /// Second-level suffixes where the site is the last three labels.
    private static let twoPartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "net.au", "org.au", "co.jp", "co.nz", "com.br",
        "com.tr", "co.in", "com.cn", "com.mx", "co.za", "github.io",
    ]

    /// The registrable part of a host ("mail.google.com" → "google.com").
    nonisolated static func site(_ url: URL?) -> String? {
        guard let host = url?.host()?.lowercased(), !host.isEmpty else { return nil }
        if host.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }) { return host }  // IP address
        let labels = host.split(separator: ".")
        guard labels.count > 2 else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        return labels.suffix(twoPartSuffixes.contains(lastTwo) ? 3 : 2).joined(separator: ".")
    }

    /// Whether a tab's page is a Favorite's site (favorites match tabs by host).
    nonisolated static func host(_ string: String?) -> String? {
        guard let string, let host = URL(string: string)?.host()?.lowercased() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
