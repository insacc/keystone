import AppKit
@testable import AppShell
import BrowserCore
import CryptoKit
import DesignSystem
import EngineKit
import Foundation
import Testing

// MARK: The command

@MainActor
@Test func newIncognitoWindowIsAFileCommand() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let registry = harness.main.registry
    let command = try #require(registry.commands.command("window.newIncognito"))
    #expect(command.title == "New Incognito Window")
    #expect(command.shortcut == KeyboardShortcut("n", modifiers: [.command, .shift]))
    #expect(command.menu == .file)
    // AppShell's own commands only; App/Sources/FeatureCheck.swift checks them with every feature's.
    #expect(registry.shortcuts.conflicts.isEmpty)
    #expect(!command.isEnabled(), "the normal window is not up yet")
    await harness.main.showWindow()
    #expect(command.isEnabled())
}

@MainActor
@Test func sharedCommandsActOnTheNormalSession() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    await harness.main.showWindow()
    let windows = harness.main.windowControllers.count
    let (shell, _) = try await harness.openSession()
    let commands = shell.registry.commands
    #expect(commands.command("not.there") == nil)
    #expect(commands.command("window.new")?.shortcut == KeyboardShortcut("n"))
    #expect(commands.command("window.new")?.menu == .file)
    #expect(shell.registry.shortcuts.conflicts.isEmpty)

    #expect(commands.perform("window.new"))
    #expect(await becomesTrue { harness.main.windowControllers.count == windows + 1 })
    #expect(shell.windowControllers.count == 1)

    // Looked up when it runs: an update replaces its command while a session is open.
    var ran = 0
    harness.main.registry.commands.register(Command(id: "app.settings", title: "New") { ran += 1 })
    #expect(commands.perform("app.settings"))
    #expect(ran == 1)
    harness.main.registry.commands.register(Command(id: "app.settings", title: "Off", isEnabled: { false }, action: {}))
    #expect(!commands.perform("app.settings"))

    #expect(commands.perform("app.quit"))
    #expect(await becomesTrue { harness.terminations == 1 })
}

@MainActor
@Test func theMenuBarFollowsTheWindowInUse() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let (shell, controller) = try await harness.openSession()
    #expect(shell.ownsMenuBar)
    #expect(!harness.main.ownsMenuBar)
    harness.main.windowBecameKey(harness.window)
    #expect(!shell.ownsMenuBar)
    #expect(harness.main.ownsMenuBar)
    shell.windowBecameKey(controller)
    #expect(shell.ownsMenuBar)
    try harness.close(controller)
    #expect(harness.main.ownsMenuBar, "back to the normal session at the end")
}

/// A double press of the shortcut: one session with two windows, not two sessions.
/// `openWindow()` shows nothing here, because the harness replaces `present`.
@MainActor
@Test func openingTwiceAtOnceSharesOneSession() async throws {
    var sessions = 0
    let harness = try await IncognitoHarness { _ in sessions += 1 }
    defer { harness.stop() }
    harness.window.window?.setFrame(NSRect(x: 100, y: 100, width: 900, height: 600), display: false)
    harness.incognito.openWindow()
    harness.incognito.openWindow()
    await harness.incognito.finishOpening()
    #expect(sessions == 1)
    let shell = try #require(harness.incognito.session)
    #expect(shell.windowControllers.count == 2)
    #expect(harness.presented.count == 2)
    #expect(shell.ownsMenuBar)
    let frame = try #require(shell.windowControllers.first?.window?.frame)
    let opener = try #require(harness.window.window)
    #expect(frame == MainWindowController.cascadedFrame(from: opener.frame,
                                                        within: (opener.screen ?? NSScreen.main)?.visibleFrame))
}

@MainActor
@Test func aSessionThatCannotStartIsReportedAndLeavesNothingOpen() async throws {
    struct NoStore: Error {}
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    await harness.main.showWindow()
    let shown = harness.presented.count
    harness.incognito.makeStore = { throw NoStore() }
    #expect(harness.main.registry.commands.perform("window.newIncognito"))
    await harness.incognito.finishOpening()
    #expect(harness.failures.count == 1)
    #expect(harness.failures.first is NoStore)
    #expect(!harness.incognito.isOpen)
    #expect(harness.presented.count == shown)
    #expect(harness.main.ownsMenuBar)
    #expect(harness.engine.incognitoProfiles.isEmpty)
}

// MARK: What a session keeps

@MainActor
@Test func incognitoPagesLeaveNothingInTheNormalStoreAndNoHistoryInTheirs() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    try await harness.main.store.setSetting("kept", to: "value")
    let (shell, _) = try await harness.openSession()
    #expect(try await shell.store.setting("kept", as: String.self) == "value", "settings carry over")
    let tab = try await harness.open(secretSite, in: shell)
    tab.finishLoading(title: "Secret")
    let other = try await harness.open(siteB, in: shell)
    other.finishLoading(title: "Other")
    await shell.tabManager.closeActive()
    try await shell.store.setSetting("private", to: 1)

    // A normal page does leave history: the same wait would have shown an incognito one.
    let normal = try await harness.open(siteA, in: harness.main)
    normal.finishLoading(title: "Normal")
    let store = harness.main.store
    let profile = try #require(harness.main.tabManager.activeSpace?.profileID)
    #expect(await becomesTrue { (try? await store.recentHistory(profile: profile, limit: 10).count) == 1 })
    await settle()

    #expect(try await store.recentHistory(profile: profile, limit: 10).map(\.url) == [siteA.absoluteString])
    let space = try #require(harness.main.tabManager.activeSpaceID)
    #expect(try await store.items(in: space).map(\.currentURL) == [siteA.absoluteString])
    #expect(try await store.archiveEntries(limit: 10).isEmpty)
    #expect(try await store.rawSetting("private") == nil)

    let incognitoProfile = try #require(shell.tabManager.activeSpace?.profileID)
    #expect(try await shell.store.recentHistory(profile: incognitoProfile, limit: 10).isEmpty)
    #expect(try await shell.store.archiveEntries(limit: 10).map(\.url) == [siteB.absoluteString],
            "closed tabs can be reopened within the session")
}

@MainActor
@Test func incognitoIconsAreNotSaved() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ks-icons-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    // Other tests share this cache and may save icons here meanwhile, so look for these two by name.
    FaviconCache.shared.keepIcons(in: folder)
    let image = try #require(Data(base64Encoded: """
        iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==
        """))
    func icon() -> URL { URL(string: "https://icons.example/\(UUID().uuidString).png")! }
    func isSaved(_ url: URL) -> Bool {
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let (shell, _) = try await harness.openSession()
    let (privateIcon, normalIcon) = (icon(), icon())
    try await harness.open(secretSite, in: shell).simulateFavicon(url: privateIcon, data: image)
    #expect(await becomesTrue { shell.tabManager.favicons.image(for: privateIcon.absoluteString) != nil })
    // The normal icon arrives later, so its file shows the wait was long enough.
    try await harness.open(siteA, in: harness.main).simulateFavicon(url: normalIcon, data: image)
    #expect(await becomesTrue { isSaved(normalIcon) })
    #expect(!isSaved(privateIcon))
    #expect(shell.tabManager.favicons !== FaviconCache.shared)
}

@MainActor
@Test func incognitoWindowsShareOneProfileApartFromTheNormalOne() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let normal = try await harness.open(siteA, in: harness.main)
    let (shell, first) = try await harness.openSession()
    let one = try await harness.open(siteA, in: shell)
    await shell.newWindow()
    let second = try #require(shell.windowController)
    #expect(second !== first)
    let two = try await harness.open(siteB, in: shell)
    #expect(second.session?.activeTab === two)
    #expect(one.profile === two.profile)
    #expect(one.profile.isIncognito)
    #expect(one.profile !== normal.profile)
    #expect(!normal.profile.isIncognito)

    // Closing one of two windows keeps the session.
    #expect(try harness.close(second))
    #expect(harness.incognito.isOpen)
    #expect(!two.isClosed)
}
