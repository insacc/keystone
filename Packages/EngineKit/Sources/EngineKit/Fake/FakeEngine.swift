import AppKit

/// In-memory engine with the same API as the CEF engine. Tabs are plain views
/// that show their URL; every engine event can be scripted with `simulate…`
/// methods on `FakeTab`. Use it to build and unit-test UI without Chromium.
@MainActor
public final class FakeEngine: Engine {
    public private(set) var isRunning = false
    public private(set) var config: EngineConfig?
    /// Saved profiles by id; in-memory ones are in `incognitoProfiles`.
    public private(set) var profiles: [String: FakeProfile] = [:]
    public private(set) var incognitoProfiles: [String: FakeProfile] = [:]
    public var requestFilter: (any RequestFilter)?

    public init() {}

    public var versionDescription: String { "FakeEngine 1.0" }

    public func start(_ config: EngineConfig) throws {
        guard !isRunning else { throw EngineError.alreadyStarted }
        self.config = config
        isRunning = true
    }

    public func shutdown() async {
        for tab in allTabs { tab.close() }
        isRunning = false
    }

    public func makeProfile(id: String, storageURL: URL) -> any EngineProfile {
        if let existing = profiles[id] { return existing }
        let profile = FakeProfile(id: id, storageURL: storageURL, engine: self)
        profiles[id] = profile
        return profile
    }

    public func makeIncognitoProfile(id: String) -> any EngineProfile {
        if let existing = incognitoProfiles[id] { return existing }
        let profile = FakeProfile(id: id, storageURL: nil, engine: self)
        incognitoProfiles[id] = profile
        return profile
    }

    public func discardProfile(id: String) { incognitoProfiles[id] = nil }

    /// Every open tab across profiles.
    public var allTabs: [FakeTab] { (Array(profiles.values) + incognitoProfiles.values).flatMap(\.tabs) }

    /// Runs the request filter the way the real engine would for a tab's request.
    public func filter(_ request: FilterRequest) -> FilterDecision {
        requestFilter?.decide(request) ?? .allow
    }
}

@MainActor
public final class FakeProfile: EngineProfile {
    public let id: String
    public let storageURL: URL?
    public let permissions = PermissionStore()
    public let fakeCookies = FakeCookieStore()
    public var cookies: any CookieStore { fakeCookies }
    public private(set) var tabs: [FakeTab] = []
    /// Every `clearData` call, in order.
    public private(set) var clearedData: [BrowsingDataTypes] = []
    weak var engine: FakeEngine?

    init(id: String, storageURL: URL?, engine: FakeEngine) {
        self.id = id
        self.storageURL = storageURL
        self.engine = engine
    }

    public func makeTab(url: URL?, options: TabOptions) -> any EngineTab {
        makeFakeTab(url: url, options: options)
    }

    /// Typed variant of `makeTab` for tests.
    public func makeFakeTab(url: URL?, options: TabOptions = TabOptions()) -> FakeTab {
        let tab = FakeTab(profile: self, options: options)
        tabs.append(tab)
        if let url { tab.load(url) }
        return tab
    }

    func remove(_ tab: FakeTab) { tabs.removeAll { $0 === tab } }

    public func clearData(_ types: BrowsingDataTypes) async {
        clearedData.append(types)
        if types.contains(.cookies) { _ = await fakeCookies.deleteCookies(for: nil, named: nil) }
        if types.contains(.permissions) { permissions.removeAll() }
    }
}

@MainActor
public final class FakeCookieStore: CookieStore {
    public private(set) var all: [EngineCookie] = []

    public func cookies(for url: URL?) async -> [EngineCookie] {
        guard let host = url?.host() else { return all }
        return all.filter { host == $0.domain || host.hasSuffix("." + $0.domain.trimmingCharacters(in: ["."])) }
    }

    public func setCookie(_ cookie: EngineCookie, for url: URL) async -> Bool {
        all.removeAll { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }
        all.append(cookie)
        return true
    }

    public func deleteCookies(for url: URL?, named name: String?) async -> Int {
        let matching = await cookies(for: url).filter { name == nil || $0.name == name }
        all.removeAll { cookie in matching.contains(cookie) }
        return matching.count
    }
}
