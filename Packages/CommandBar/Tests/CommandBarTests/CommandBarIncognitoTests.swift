import AppKit
import AppShell
import BrowserCore
@testable import CommandBar
import DesignSystem
import EngineKit
import Foundation
import Testing

@MainActor
private func makeShell(isIncognito: Bool) async throws -> Shell {
    let shell = Shell(store: try .inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-cb-incognito"), isIncognito: isIncognito)
    shell.registry.install(CommandBarFeature())
    await shell.tabManager.start()
    return shell
}

@MainActor
@Test(arguments: [true, false]) func openHistoryIsAbsentOnlyInIncognito(isIncognito: Bool) async throws {
    let shell = try await makeShell(isIncognito: isIncognito)
    defer { shell.tabManager.stop() }
    let commands = shell.registry.commands
    #expect((commands.command("history.show") == nil) == isIncognito)
    for id in ["tab.new", "address.focus", "tab.reopen"] { #expect(commands.command(id) != nil, "\(id)") }
    let pool = await CommandBarModel.loadPool(tabs: shell.tabManager, commands: commands)
    #expect(pool.commands.contains { $0.title == "Open History" } == !isIncognito)
}

/// Opening the command bar shares live tabs' icons with the cache its rows read: the session's own.
@MainActor
@Test func theCommandBarKeepsIncognitoIconsInTheSession() async throws {
    let shell = try await makeShell(isIncognito: true)
    defer { shell.tabManager.stop() }
    let id = try #require(await shell.tabManager.openTab(URL(string: "https://a.test/")!))
    let tab = try #require(shell.tabManager.liveTab(for: id) as? FakeTab)
    let icon = URL(string: "data:image/png;base64,\(UUID().uuidString)")!
    let image = try #require(Data(base64Encoded: """
        iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==
        """))
    tab.simulateFavicon(url: icon, data: image)
    for _ in 0..<100 where shell.tabManager.tabStates[id]?.favicon == nil { try await Task.sleep(for: .milliseconds(10)) }
    _ = await CommandBarModel.loadPool(tabs: shell.tabManager, commands: shell.registry.commands)
    #expect(shell.tabManager.favicons.image(for: icon.absoluteString) != nil)
    #expect(FaviconCache.shared.image(for: icon.absoluteString) == nil)
}

/// ⇧⌘T reaches only tabs closed in the same session.
@MainActor
@Test func reopeningStaysWithinTheSession() async throws {
    let normal = try await makeShell(isIncognito: false)
    let incognito = try await makeShell(isIncognito: true)
    defer {
        normal.tabManager.stop()
        incognito.tabManager.stop()
    }
    await normal.tabManager.openTab(URL(string: "https://normal.test/")!)
    await normal.tabManager.closeActive()
    await CommandBarPresenter.reopenClosedTab(incognito.tabManager)
    #expect(incognito.tabManager.activeTab == nil)
    await incognito.tabManager.openTab(URL(string: "https://private.test/")!)
    await incognito.tabManager.closeActive()
    await CommandBarPresenter.reopenClosedTab(incognito.tabManager)
    #expect(incognito.tabManager.activeTab?.state.url?.host() == "private.test")
}
