import AppKit
import CEFBridge
import EngineKit

/// A CEF request context with its own storage directory, or with none (in memory only).
@MainActor
public final class CEFProfile: EngineProfile {
    public let id: String
    public let storageURL: URL?
    public let permissions = PermissionStore()
    let ksProfile: KSProfile
    private let cookieStore: CEFCookieStore
    unowned let engine: CEFEngine
    /// Open tabs, kept alive until they close.
    public private(set) var tabs: [CEFTab] = []

    init(id: String, storageURL: URL?, engine: CEFEngine) {
        self.id = id
        self.storageURL = storageURL
        self.engine = engine
        let directory = storageURL.map { (try? CEFEngine.canonicalDirectory($0)) ?? $0 }
        ksProfile = KSProfile(cachePath: directory?.path)
        cookieStore = CEFCookieStore(profile: ksProfile)
    }

    public var cookies: any CookieStore { cookieStore }

    public func makeTab(url: URL?, options: TabOptions) -> any EngineTab {
        makeCEFTab(url: url, options: options)
    }

    /// Typed variant of `makeTab`.
    public func makeCEFTab(url: URL?, options: TabOptions = TabOptions()) -> CEFTab {
        let tab = CEFTab(profile: self, url: url, options: options)
        tabs.append(tab)
        return tab
    }

    func adopt(_ tab: CEFTab) { tabs.append(tab) }
    func remove(_ tab: CEFTab) { tabs.removeAll { $0 === tab } }

    public func clearData(_ types: BrowsingDataTypes) async {
        if types.contains(.cookies) { _ = await cookieStore.deleteCookies(for: nil, named: nil) }
        if types.contains(.cache) {
            await withCheckedContinuation { done in ksProfile.clearHTTPCache { done.resume() } }
        }
        if types.contains(.authCredentials) {
            await withCheckedContinuation { done in ksProfile.clearAuthCredentials { done.resume() } }
        }
        if types.contains(.siteStorage) {
            // CEF has no profile-wide storage wipe; clear every origin open in this profile.
            for tab in tabs { await tab.clearSiteStorageForCurrentOrigin() }
        }
        if types.contains(.permissions) { permissions.removeAll() }
    }
}

@MainActor
final class CEFCookieStore: CookieStore {
    private let profile: KSProfile

    init(profile: KSProfile) { self.profile = profile }

    func cookies(for url: URL?) async -> [EngineCookie] {
        let list: [KSCookie] = await withCheckedContinuation { done in
            profile.visitCookies(forURL: url?.absoluteString) { done.resume(returning: $0) }
        }
        return list.map {
            EngineCookie(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
                         isSecure: $0.secure, isHTTPOnly: $0.httpOnly, expires: $0.expires)
        }
    }

    func setCookie(_ cookie: EngineCookie, for url: URL) async -> Bool {
        let value = KSCookie()
        value.name = cookie.name
        value.value = cookie.value
        value.domain = cookie.domain
        value.path = cookie.path
        value.secure = cookie.isSecure
        value.httpOnly = cookie.isHTTPOnly
        value.expires = cookie.expires
        return await withCheckedContinuation { done in
            profile.setCookie(value, forURL: url.absoluteString) { done.resume(returning: $0) }
        }
    }

    func deleteCookies(for url: URL?, named name: String?) async -> Int {
        await withCheckedContinuation { done in
            profile.deleteCookies(forURL: url?.absoluteString, name: name) { done.resume(returning: $0) }
        }
    }
}

extension KSCookie: @unchecked @retroactive Sendable {}
