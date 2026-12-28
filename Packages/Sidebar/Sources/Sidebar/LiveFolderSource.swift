import BrowserCore
import Foundation

/// Where a live folder's tabs come from.
enum LiveFolderSource: Codable, Equatable, Sendable {
    case feed(url: URL)
    case gitHubPullRequests(owner: String, repository: String)
}

enum LiveFolderSourceKind: String, CaseIterable, Identifiable, Sendable {
    case feed, gitHubPullRequests

    var id: String { rawValue }

    var title: String {
        switch self {
        case .feed: LiveFolderText.feedKind
        case .gitHubPullRequests: LiveFolderText.gitHubKind
        }
    }

    var placeholder: String {
        switch self {
        case .feed: LiveFolderText.feedPlaceholder
        case .gitHubPullRequests: LiveFolderText.gitHubPlaceholder
        }
    }
}

// MARK: Reading what the user typed

extension LiveFolderSource {
    static func parse(_ input: String, as kind: LiveFolderSourceKind) throws(LiveFolderError) -> LiveFolderSource {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .feed: return .feed(url: try feedURL(trimmed))
        case .gitHubPullRequests: return try repository(trimmed)
        }
    }

    /// An https address. `http://` is upgraded: App Transport Security blocks plain http.
    private static func feedURL(_ input: String) throws(LiveFolderError) -> URL {
        var address = input
        if let separator = input.range(of: "://") {
            guard ["http", "https"].contains(input[..<separator.lowerBound].lowercased()) else {
                throw .invalidFeedAddress
            }
            address = String(input[separator.upperBound...])
        } else if input.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:(?![0-9])/) != nil {
            throw .invalidFeedAddress  // "mailto:…"; "example.com:8443/feed" is a host and port
        }
        guard !address.contains(where: \.isWhitespace), let url = URL(string: "https://" + address),
              let host = url.host(), !host.isEmpty else { throw .invalidFeedAddress }
        return url
    }

    /// `owner/name`, or the repository's github.com address.
    private static func repository(_ input: String) throws(LiveFolderError) -> LiveFolderSource {
        var path = input[...]
        if let prefix = path.prefixMatch(of: /(https?:\/\/)?(www\.)?github\.com\//.ignoresCase()) {
            path = path[prefix.range.upperBound...]
        }
        if path.hasSuffix("/") { path = path.dropLast() }
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3, parts[2] == "pulls" { parts.removeLast() }
        guard parts.count == 2 else { throw .invalidRepository }
        if parts[1].hasSuffix(".git") { parts[1].removeLast(4) }
        // "." and ".." would point the request at another API path.
        let isValid = parts.allSatisfy { $0.wholeMatch(of: /[A-Za-z0-9_.\-]+/) != nil && $0 != "." && $0 != ".." }
        guard isValid else { throw .invalidRepository }
        return .gitHubPullRequests(owner: parts[0], repository: parts[1])
    }
}

// MARK: Saved state

/// A live folder's source and refresh state, kept in `FolderPayload.live`.
struct LiveFolderPayload: Codable, Equatable, Sendable {
    var source: LiveFolderSource
    /// Start of the last refresh, successful or not; drives scheduling.
    var lastAttemptAt: Date?
    /// End of the last successful refresh; shown in the menu and tooltip.
    var lastRefreshedAt: Date?
    /// Message of the last failed refresh; nil after a success.
    var lastError: String?
    /// Entry keys (links) the user removed; never re-added while the source still lists them.
    var dismissed: [String] = []
    /// The tabs the folder added itself, with their entry keys. Split View can leave other
    /// tabs in the folder; those are the user's, and a refresh never changes them.
    var added: [SidebarItemID: String] = [:]

    static let refreshInterval: TimeInterval = 30 * 60
    static let maximumItems = 25
    static let maximumDismissed = 500

    func isDue(at now: Date) -> Bool {
        guard let lastAttemptAt else { return true }
        return now.timeIntervalSince(lastAttemptAt) >= Self.refreshInterval
    }

    /// Whether the folder added this tab. A tab since pinned to another page is the user's.
    func isAdded(_ item: SidebarItem) -> Bool {
        guard item.kind == .tab, let key = added[item.id] else { return false }
        return item.pinnedURL == key
    }

    /// "Updated 5 minutes ago", or what went wrong.
    func statusText(now: Date = Date()) -> String {
        if let lastError { return LiveFolderText.failed(lastError) }
        guard let lastRefreshedAt else { return LiveFolderText.notRefreshedYet }
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return LiveFolderText.updated(formatter.localizedString(for: lastRefreshedAt, relativeTo: now))
    }

    var symbolName: String {
        if lastError != nil { return "exclamationmark.triangle" }
        return switch source {
        case .feed: "dot.radiowaves.up.forward"
        case .gitHubPullRequests: "arrow.triangle.pull"
        }
    }
}

// MARK: A fetch's result

struct LiveFolderEntry: Equatable, Sendable {
    /// The entry's absolute link; matches it to a tab's `pinnedURL`.
    var key: String
    var title: String
}

struct LiveFolderFeed: Equatable, Sendable {
    var title: String
    var entries: [LiveFolderEntry]
}

enum LiveFolderError: Error, Equatable, Sendable {
    case invalidFeedAddress
    case invalidRepository
    case unreachable(host: String)
    case httpStatus(host: String, code: Int)
    case notAFeed
    case tooLarge
    case repositoryNotFound
    case rateLimited
    /// Cancelled, or the folder could not be saved.
    case notCreated

    var message: String {
        switch self {
        case .invalidFeedAddress: LiveFolderText.invalidFeedAddress
        case .invalidRepository: LiveFolderText.invalidRepository
        case .unreachable(let host): LiveFolderText.unreachable(host)
        case .httpStatus(let host, let code): LiveFolderText.httpStatus(host, code)
        case .notAFeed: LiveFolderText.notAFeed
        case .tooLarge: LiveFolderText.tooLarge
        case .repositoryNotFound: LiveFolderText.repositoryNotFound
        case .rateLimited: LiveFolderText.rateLimited
        case .notCreated: LiveFolderText.notCreated
        }
    }
}

/// Every string of the feature that the user sees.
enum LiveFolderText {
    static let newLiveFolder = "New Live Folder…"
    static let refresh = "Refresh"
    static let rename = "Rename"
    static let deleteFolder = "Delete Folder"
    static let removeFromFolder = "Remove from Folder"
    static let sheetTitle = "New Live Folder"
    static let sourcePicker = "Source"
    static let feedKind = "RSS or Atom Feed"
    static let gitHubKind = "GitHub Pull Requests"
    static let feedPlaceholder = "https://example.com/feed.xml"
    static let gitHubPlaceholder = "owner/repository"
    static let create = "Create"
    static let cancel = "Cancel"
    static let notRefreshedYet = "Not refreshed yet"
    static let invalidFeedAddress = "Enter a feed address that starts with https://."
    static let invalidRepository = "Enter a repository as owner/name or its github.com address."
    static let notAFeed = "That address isn't an RSS or Atom feed."
    static let tooLarge = "The feed is larger than 5 MB."
    static let repositoryNotFound = "Repository not found. Private repositories aren't supported yet."
    static let rateLimited = "GitHub's limit for requests without signing in was reached. Try again later."
    static let notCreated = "Couldn't create the folder."

    static func unreachable(_ host: String) -> String { "Couldn't reach \(host)." }
    static func httpStatus(_ host: String, _ code: Int) -> String { "\(host) answered with error \(code)." }
    static func updated(_ relative: String) -> String { "Updated \(relative)" }
    static func failed(_ message: String) -> String { "Couldn't refresh: \(message)" }
    static func pullRequestsTitle(_ repository: String) -> String { "\(repository) Pull Requests" }
    static func accessibilityLabel(_ title: String) -> String { "Live folder: \(title)" }
}
