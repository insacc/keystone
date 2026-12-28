import AppKit
import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Protection
import SwiftUI
import Testing

@MainActor
private struct Harness {
    let shell: Shell
    let engine: FakeEngine
    let controller: ProtectionController
    let directory: URL
    var tabs: TabManager { shell.tabManager }

    init() async throws {
        directory = try temporaryDirectory()
        engine = FakeEngine()
        shell = Shell(store: try BrowserStore.inMemory(), engine: engine,
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-protection"))
        let lists = FilterLists(directory: directory) { _ in Data(rules.utf8) }
        controller = ProtectionController(tabs: shell.tabManager, lists: lists)
        await ProtectionFeature.install(controller, shell: shell).value
        await shell.tabManager.start()
    }

    func open(_ url: String) async throws -> FakeTab {
        let id = try #require(await tabs.openTab(URL(string: url)!))
        return try #require(tabs.liveTab(for: id) as? FakeTab)
    }

    /// Finishes the tab's load and waits until TabManager has seen it.
    func finishLoading(_ tab: FakeTab) async throws {
        tab.finishLoading()
        for _ in 0..<100 {
            if tabs.tabStates.values.contains(where: { $0.url == tab.state.url && !$0.isLoading }) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func cleanUp() {
        tabs.stop()
        controller.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}

/// The blocked count is never cut off: in a narrow sidebar the address gives way instead.
@MainActor
@Test func shieldCountKeepsItsWidthInATightURLBar() async throws {
    let harness = try await Harness()
    defer { harness.cleanUp() }
    let tab = try await harness.open("https://news.example/")
    try await harness.finishLoading(tab)
    let shield = try #require(harness.shell.registry.urlBarAccessories.accessories(in: .trailing)
        .first { $0.id == "protection.shield" })
    func width(offered: CGFloat) -> CGFloat {
        NSHostingController(rootView: shield.makeView()).sizeThatFits(in: CGSize(width: offered, height: 36)).width
    }
    let iconOnly = width(offered: 500)
    for _ in 0..<15 {
        _ = harness.engine.filter(FilterRequest(url: URL(string: "https://ads.example/a.js")!, resourceType: .script,
                                                initiator: "https://news.example/", tabID: tab.id))
    }
    #expect(harness.controller.blockedCount(for: tab) == 15)
    let whole = width(offered: 500)
    #expect(whole > iconOnly + 8, "the count shows")
    #expect(width(offered: 20) == whole)
}

@MainActor
@Test func installsTheFilterAndURLBarControls() async throws {
    let harness = try await Harness()
    #expect(harness.engine.requestFilter is ContentBlocker)
    let registry = harness.shell.registry
    #expect(registry.urlBarAccessories.accessories(in: .leading).map(\.id) == ["protection.siteControls"])
    #expect(registry.urlBarAccessories.accessories(in: .trailing).map(\.id) == ["protection.shield"])
    #expect(registry.settingsPanes.sections.contains { $0.id == "protection" && $0.tab == .general })
    #expect(registry.commands.command("protection.toggleSite") != nil)

    let tab = try await harness.open("https://news.example/")
    #expect(harness.engine.filter(FilterRequest(url: URL(string: "https://news.example/")!, resourceType: .mainFrame,
                                                initiator: nil, tabID: tab.id)) == .allow)
    let adScript = FilterRequest(url: URL(string: "https://ads.example/a.js")!, resourceType: .script,
                                 initiator: "https://news.example", tabID: tab.id)
    #expect(harness.engine.filter(adScript) == .block)
    #expect(harness.engine.filter(adScript) == .block)
    #expect(harness.controller.blockedCount(for: tab) == 2)
    harness.cleanUp()
}

@MainActor
@Test func cosmeticFiltersAreInjectedPerPage() async throws {
    let harness = try await Harness()
    let tab = try await harness.open("https://news.example/story")
    tab.javaScriptHandler = { _ in ["classes": ["ad-banner", "article"], "ids": [String]()] }
    try await harness.finishLoading(tab)
    await harness.controller.tabStatesChanged()
    let css = tab.injectedCSS.values.joined(separator: "\n")
    #expect(css.contains(".sponsored"), "site-specific")
    #expect(css.contains(".ad-banner"), "generic, from the page's classes")

    // Turning blocking off for the site removes nothing already on screen but the
    // next page of that site gets no CSS.
    await harness.controller.setBlocking(false, for: "news.example")
    #expect(harness.controller.allowlist == ["news.example"])
    let saved = try await harness.shell.store.setting(ProtectionController.allowlistKey, as: [String].self)
    #expect(saved == ["news.example"])
    let next = try await harness.open("https://news.example/other")
    try await harness.finishLoading(next)
    await harness.controller.tabStatesChanged()
    #expect(next.injectedCSS.isEmpty)
    harness.cleanUp()
}

@MainActor
@Test func clearCookiesAndReloadOnlyTouchesTheSite() async throws {
    let harness = try await Harness()
    let tab = try await harness.open("https://news.example/")
    let cookies = tab.profile.cookies
    _ = await cookies.setCookie(EngineCookie(name: "a", value: "1", domain: "news.example"),
                                for: URL(string: "https://news.example/")!)
    _ = await cookies.setCookie(EngineCookie(name: "b", value: "2", domain: "other.example"),
                                for: URL(string: "https://other.example/")!)
    let removed = await harness.controller.clearCookiesAndReload(tab)
    #expect(removed == 1)
    #expect(await cookies.cookies(for: nil).map(\.name) == ["b"])
    harness.cleanUp()
}

@MainActor
@Test func globalSwitchIsPersisted() async throws {
    let harness = try await Harness()
    await harness.controller.setEnabled(false)
    #expect(!harness.controller.blocker.isEnabled)
    #expect(try await harness.shell.store.setting(ProtectionController.enabledKey, as: Bool.self) == false)
    #expect(!harness.controller.isBlocking(site: "news.example"))
    harness.cleanUp()
}

@Test func permissionOriginsMatchTheEngine() {
    #expect(permissionOrigin(of: URL(string: "https://meet.example/room")) == "https://meet.example")
    #expect(permissionOrigin(of: URL(string: "http://localhost:8080/")) == "http://localhost:8080")
    #expect(permissionOrigin(of: URL(string: "https://a.example:443/")) == "https://a.example")
}
