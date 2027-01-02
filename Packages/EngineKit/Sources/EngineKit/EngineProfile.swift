import Foundation

/// An isolated browsing profile: its own cookies, storage, cache and permissions.
/// Keystone maps each BrowserCore profile (and therefore each Space's profile) to one.
@MainActor
public protocol EngineProfile: AnyObject {
    var id: String { get }
    /// Where its data is kept; nil when it lives only in memory.
    var storageURL: URL? { get }

    /// Creates a tab. Its `view` can be put on screen immediately; the page starts
    /// loading right away (also while hidden, like a background tab).
    func makeTab(url: URL?, options: TabOptions) -> any EngineTab

    /// Clears the given kinds of data for the whole profile.
    func clearData(_ types: BrowsingDataTypes) async

    var cookies: any CookieStore { get }

    /// Remembered permission decisions, consulted before asking the tab delegate.
    var permissions: PermissionStore { get }
}

public extension EngineProfile {
    /// Nothing this profile stores reaches the disk.
    var isIncognito: Bool { storageURL == nil }
}

public struct BrowsingDataTypes: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let cookies = BrowsingDataTypes(rawValue: 1 << 0)
    public static let cache = BrowsingDataTypes(rawValue: 1 << 1)
    public static let authCredentials = BrowsingDataTypes(rawValue: 1 << 2)
    /// localStorage, IndexedDB, service workers, cache storage. The CEF engine can
    /// only clear this for origins currently open in a tab of the profile.
    public static let siteStorage = BrowsingDataTypes(rawValue: 1 << 3)
    public static let permissions = BrowsingDataTypes(rawValue: 1 << 4)

    public static let all: BrowsingDataTypes = [.cookies, .cache, .authCredentials, .siteStorage, .permissions]
}

public struct EngineCookie: Sendable, Hashable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var isSecure: Bool
    public var isHTTPOnly: Bool
    public var expires: Date?

    public init(name: String, value: String, domain: String, path: String = "/",
                isSecure: Bool = false, isHTTPOnly: Bool = false, expires: Date? = nil) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
        self.expires = expires
    }
}

@MainActor
public protocol CookieStore: AnyObject {
    /// All cookies, or only those that would be sent to `url`.
    func cookies(for url: URL?) async -> [EngineCookie]
    /// Sets a cookie as if `url` had set it. Returns false if rejected.
    @discardableResult
    func setCookie(_ cookie: EngineCookie, for url: URL) async -> Bool
    /// Deletes matching cookies (`url == nil`: all; `name == nil`: every name). Returns the count deleted.
    @discardableResult
    func deleteCookies(for url: URL?, named name: String?) async -> Int
}
