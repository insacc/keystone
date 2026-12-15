import AppShell
import EngineKit
import Foundation
@testable import Protection
import Testing

let rules = """
! Test list
||ads.example^
||tracker.example/pixel$image
@@||ads.example/allowed.js
news.example##.sponsored
##.ad-banner
#@#.ad-banner-ok
"""

private func request(_ url: String, _ type: ResourceType = .script, page: String = "https://news.example",
                     tab: TabID? = nil) -> FilterRequest {
    FilterRequest(url: URL(string: url)!, resourceType: type, initiator: page, tabID: tab)
}

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(ProtectionFeature())
    #expect(registry.installedFeatureIDs == [ProtectionFeature.id])
}

// MARK: adblock-rust

@Test func engineBlocksMatchingRequestsAndHonoursExceptions() {
    let engine = AdblockEngine(rules: rules)
    #expect(engine.shouldBlock("https://ads.example/banner.js", source: "https://news.example", type: .script))
    #expect(!engine.shouldBlock("https://ads.example/allowed.js", source: "https://news.example", type: .script))
    #expect(!engine.shouldBlock("https://cdn.example/app.js", source: "https://news.example", type: .script))
    #expect(engine.shouldBlock("https://tracker.example/pixel?id=1", source: "https://news.example", type: .image))
    #expect(!engine.shouldBlock("https://tracker.example/pixel?id=1", source: "https://news.example", type: .script),
            "$image only matches images")
    #expect(engine.filterCount == 3)
}

@Test func engineSurvivesSerialization() throws {
    let engine = AdblockEngine(rules: rules)
    let restored = try #require(AdblockEngine(serialized: engine.serialized()))
    #expect(restored.shouldBlock("https://ads.example/x.js", source: "https://a.example", type: .script))
    #expect(restored.filterCount == engine.filterCount)
    #expect(AdblockEngine(serialized: Data("nonsense".utf8)) == nil)
    #expect(AdblockEngine(serialized: Data()) == nil)
}

@Test func cosmeticFiltersForAPage() {
    let engine = AdblockEngine(rules: rules)
    let cosmetics = engine.cosmetics(for: "https://news.example/story")
    #expect(cosmetics.hide.contains(".sponsored"))
    #expect(!engine.cosmetics(for: "https://other.example/").hide.contains(".sponsored"))
    let generic = engine.hiddenSelectors(classes: ["ad-banner", "article"], ids: [], exceptions: cosmetics.exceptions)
    #expect(generic == [".ad-banner"])
    #expect(ProtectionController.css(hiding: [".a", ".b"]) == ".a,\n.b { display: none !important; }")
    #expect(ProtectionController.css(hiding: []) == nil)
}

// MARK: Request filter

@Test func blockerCountsPerTabAndResetsOnNavigation() {
    let blocker = ContentBlocker()
    blocker.engine = AdblockEngine(rules: rules)
    let tab = TabID()
    #expect(blocker.decide(request("https://news.example/", .mainFrame, tab: tab)) == .allow)
    #expect(blocker.decide(request("https://ads.example/1.js", tab: tab)) == .block)
    #expect(blocker.decide(request("https://ads.example/2.js", tab: tab)) == .block)
    #expect(blocker.decide(request("https://cdn.example/app.js", tab: tab)) == .allow)
    #expect(blocker.blockedCount(for: tab) == 2)
    #expect(blocker.decide(request("https://news.example/next", .mainFrame, tab: tab)) == .allow)
    #expect(blocker.blockedCount(for: tab) == 0, "a new page starts from zero")
    #expect(blocker.decide(request("data:text/plain,hi", tab: tab)) == .allow)
}

@Test func allowlistAndGlobalSwitch() {
    let blocker = ContentBlocker()
    blocker.engine = AdblockEngine(rules: rules)
    let tab = TabID()
    _ = blocker.decide(request("https://www.news.example/", .mainFrame, page: "", tab: tab))
    blocker.allowlist = ["news.example"]
    #expect(blocker.decide(request("https://ads.example/1.js", tab: tab)) == .allow, "site allowlisted (www. ignored)")
    #expect(!blocker.isBlocking(site: "news.example"))
    blocker.allowlist = []
    #expect(blocker.decide(request("https://ads.example/1.js", tab: tab)) == .block)
    blocker.isEnabled = false
    #expect(blocker.decide(request("https://ads.example/1.js", tab: tab)) == .allow)
    blocker.isEnabled = true
    blocker.engine = nil
    #expect(blocker.decide(request("https://ads.example/1.js", tab: tab)) == .allow, "no lists yet: allow")
}

@Test func blockerIsSafeUnderConcurrentLoad() {
    let blocker = ContentBlocker()
    blocker.engine = AdblockEngine(rules: rules)
    let tabs = (0..<8).map { _ in TabID() }
    DispatchQueue.concurrentPerform(iterations: 8000) { index in
        let tab = tabs[index % tabs.count]
        let url = index.isMultiple(of: 2) ? "https://ads.example/\(index).js" : "https://cdn.example/\(index).js"
        _ = blocker.decide(request(url, tab: tab))
    }
    #expect(tabs.map(blocker.blockedCount(for:)).reduce(0, +) == 4000)
}

// MARK: Filter lists

final class FetchLog: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    var fail = false
    func record(_ url: URL) { lock.withLock { urls.append(url) } }
    var count: Int { lock.withLock { urls.count } }
}

func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("protection-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@Test func listsDownloadOnceThenLoadFromTheCompiledCache() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = FetchLog()
    let fetch: @Sendable (URL) async throws -> Data = { url in
        log.record(url)
        if log.fail { throw URLError(.notConnectedToInternet) }
        return Data((url.lastPathComponent == "easylist.txt" ? "||ads.example^" : "||tracker.example^").utf8)
    }
    let lists = FilterLists(directory: directory, fetch: fetch)
    let engine = try #require(await lists.load())
    #expect(log.count == 2)
    #expect(engine.shouldBlock("https://tracker.example/t.js", source: "https://a.example", type: .script))
    #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("engine.dat").path))
    #expect(await lists.status.filterCount == 2)

    // Next launch: compiled cache, no download.
    let again = FilterLists(directory: directory, fetch: fetch)
    let cached = try #require(await again.load())
    #expect(log.count == 2)
    #expect(cached.shouldBlock("https://ads.example/a.js", source: "https://a.example", type: .script))
    #expect(await again.refreshIfStale() == nil, "fresh lists are not refreshed")

    // A week later the lists refresh; a failed download keeps the old ones.
    let later = FilterLists(directory: directory, fetch: fetch, now: { Date().addingTimeInterval(8 * 86400) })
    #expect(await later.needsRefresh)
    log.fail = true
    #expect(await later.refreshIfStale() == nil)
    #expect(await later.status.lastError != nil)
    #expect(await later.load() != nil, "old cache still loads")
}
