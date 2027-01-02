import AppKit
@testable import AppShell
import BrowserCore
import EngineKit
import Foundation
import Testing

/// A normal session with one window, and the controller that opens incognito ones.
/// Nothing goes on screen: presenting a window only records it.
@MainActor
final class IncognitoHarness {
    let engine = FakeEngine()
    let main: Shell
    let window: MainWindowController
    let incognito: IncognitoController
    private(set) var presented: [NSWindowController] = []
    private(set) var terminations = 0
    private(set) var failures: [any Error] = []

    init(installFeatures: @escaping (FeatureRegistry) -> Void = { _ in }) async throws {
        main = Shell(store: try .inMemory(), engine: engine, engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-incognito"))
        incognito = IncognitoController(
            main: main, sharedCommandIDs: ["app.settings", "app.quit", "window.new", "window.newIncognito", "not.there"],
            installFeatures: installFeatures)
        await main.tabManager.start()
        window = main.addWindow(main.tabManager.primarySession)
        main.present = { [weak self] in self?.presented.append($0) }
        main.terminate = { [weak self] in self?.terminations += 1 }
        incognito.reportFailure = { [weak self] in self?.failures.append($0) }
    }

    /// A session with one window in use, as `openWindow()` leaves it.
    func openSession() async throws -> (shell: Shell, window: MainWindowController) {
        let shell = try await incognito.startSession()
        await shell.tabManager.start()
        let controller = shell.addWindow(shell.tabManager.primarySession)
        shell.windowBecameKey(controller)
        return (shell, controller)
    }

    func open(_ url: URL, in shell: Shell) async throws -> FakeTab {
        let id = try #require(await shell.tabManager.openTab(url))
        return try #require(shell.tabManager.liveTab(for: id) as? FakeTab)
    }

    /// What clicking a window's close button does.
    @discardableResult
    func close(_ controller: MainWindowController) throws -> Bool {
        guard controller.windowShouldClose(try #require(controller.window)) else { return false }
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        return true
    }

    func stop() {
        incognito.sessionEnded()
        main.tabManager.stop()
    }
}

@MainActor
func becomesTrue(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<200 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

let secretSite = URL(string: "https://secret.example/page")!
