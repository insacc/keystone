@testable import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Protection
import Testing

/// One feature installed in the normal shell and in an incognito session, as the app does.
@MainActor
private final class Session {
    let engine = FakeEngine()
    let main: Shell
    let controller: IncognitoController
    let shell: Shell
    private let directory: URL
    var blocker: ContentBlocker { engine.requestFilter as! ContentBlocker }  // swiftlint:disable:this force_cast

    init(allowlist: [String] = []) async throws {
        directory = try temporaryDirectory()
        main = Shell(store: try .inMemory(), engine: engine, engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-prot-incognito"))
        try await main.store.setSetting(ProtectionController.allowlistKey, to: allowlist)
        let feature = ProtectionFeature(listsDirectory: directory) { _ in Data(rules.utf8) }
        main.registry.install(feature)
        controller = IncognitoController(main: main, sharedCommandIDs: []) { $0.install(feature) }
        await main.tabManager.start()
        shell = try await controller.startSession()
        await shell.tabManager.start()
        // The feature starts the filter in the background.
        for _ in 0..<300 where (engine.requestFilter as? ContentBlocker)?.engine == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try #require((engine.requestFilter as? ContentBlocker)?.engine)
    }

    func open(_ url: String, in shell: Shell) async throws -> FakeTab {
        let id = try #require(await shell.tabManager.openTab(URL(string: url)!))
        let tab = try #require(shell.tabManager.liveTab(for: id) as? FakeTab)
        _ = engine.filter(FilterRequest(url: URL(string: url)!, resourceType: .mainFrame, initiator: nil, tabID: tab.id))
        return tab
    }

    /// An ad requested by a page in `tab`.
    func requestAd(_ tab: FakeTab) -> FilterDecision {
        engine.filter(FilterRequest(url: URL(string: "https://ads.example/a.js")!, resourceType: .script,
                                    initiator: "https://news.example", tabID: tab.id))
    }

    func savedAllowlist() async throws -> [String] {
        try await main.store.setting(ProtectionController.allowlistKey, as: [String].self) ?? []
    }

    func end() {
        controller.sessionEnded()
        main.tabManager.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    return condition()
}

@MainActor
@Test func adsAreBlockedAndCountedInIncognitoTabs() async throws {
    let session = try await Session()
    defer { session.end() }
    let filter = session.blocker
    let registry = session.shell.registry
    #expect(registry.urlBarAccessories.accessories.map(\.id) == ["protection.siteControls", "protection.shield"])
    #expect(registry.settingsPanes.sections.allSatisfy { !$0.id.hasPrefix("protection") })

    let tab = try await session.open("https://news.example/", in: session.shell)
    let normal = try await session.open("https://news.example/", in: session.main)
    #expect(session.requestAd(tab) == .block)
    #expect(session.requestAd(tab) == .block)
    #expect(filter.blockedCount(for: tab.id) == 2)
    #expect(filter.blockedCount(for: normal.id) == 0)
    #expect(session.blocker === filter, "no second filter")
    // The cosmetic rules reach incognito pages too.
    #expect(await eventually { tab.injectedCSS.values.contains { $0.contains(".sponsored") } })
}

@MainActor
@Test func aSiteAllowedInIncognitoIsBlockedAgainAfterwardsAndNeverSaved() async throws {
    let session = try await Session(allowlist: ["saved.example"])
    defer { session.end() }
    let tab = try await session.open("https://news.example/", in: session.shell)
    let normal = try await session.open("https://news.example/", in: session.main)
    #expect(session.requestAd(tab) == .block)

    #expect(session.shell.registry.commands.perform("protection.toggleSite"))
    #expect(await eventually { session.blocker.allowlist == ["news.example", "saved.example"] })
    #expect(session.requestAd(tab) == .allow)
    #expect(session.requestAd(normal) == .allow, "one filter serves both")
    #expect(try await session.savedAllowlist() == ["saved.example"])
    #expect(try await session.shell.store.setting(ProtectionController.allowlistKey, as: [String].self)
        == ["saved.example"], "only what was copied at the start")

    session.controller.sessionEnded()
    #expect(session.blocker.allowlist == ["saved.example"])
    #expect(session.requestAd(normal) == .block)
    #expect(try await session.savedAllowlist() == ["saved.example"])
}

/// Turning blocking back on there would have to change the saved list, so it is not offered.
@MainActor
@Test func incognitoCannotChangeTheSavedList() async throws {
    let session = try await Session(allowlist: ["news.example"])
    defer { session.end() }
    _ = try await session.open("https://news.example/", in: session.shell)
    _ = try await session.open("https://news.example/", in: session.main)
    #expect(session.shell.registry.commands.command("protection.toggleSite")?.isEnabled() == false)
    #expect(session.main.registry.commands.command("protection.toggleSite")?.isEnabled() == true)
}
