import AppKit
import AppShell
import BrowserCore
import EngineKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine: any Engine
    let dataDirectory: URL
    private(set) var shell: Shell?
    private var terminationSource: (any DispatchSourceSignal)?

    init(engine: any Engine, dataDirectory: URL) {
        self.engine = engine
        self.dataDirectory = dataDirectory
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store: BrowserStore
        do {
            try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
            store = try BrowserStore.open(at: dataDirectory.appendingPathComponent("Keystone.sqlite"))
        } catch {
            let alert = NSAlert()
            alert.messageText = "Keystone cannot open its database"
            alert.informativeText = "\(error)"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        // Profiles must be direct children of CEF's root_cache_path (main.swift),
        // or CEF refuses them and falls back to its default profile.
        let shell = Shell(store: store, engine: engine,
                          engineStorageRoot: dataDirectory.appendingPathComponent("Engine"))
        self.shell = shell
        installFeatures(into: shell.registry)
        shell.rebuildMenu()
        installTerminationHandler()
        // URLs on the command line open as tabs (`Keystone https://example.com`).
        let launchURLs = CommandLine.arguments.dropFirst()
            .compactMap(URL.init(string:))
            .filter { ["http", "https", "file"].contains($0.scheme ?? "") }
        Task {
            await shell.showWindow()
            for url in launchURLs { await shell.tabManager.openTab(url) }
            NSApp.activate()
        }
    }

    /// Links opened from other apps, once Keystone is a URL handler.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let shell else { return }
        Task { for url in urls { await shell.tabManager.openTab(url) } }
    }

    /// SIGTERM (logout, `kill`) quits through the normal path so state is saved.
    private func installTerminationHandler() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.shell?.quit() }
        }
        source.resume()
        terminationSource = source
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}
