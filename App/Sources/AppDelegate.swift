import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine: any Engine
    let dataDirectory: URL
    private(set) var shell: Shell?
    /// Sparkle auto-update (Release builds only).
    private var updates: Updates?
    private var terminationSource: (any DispatchSourceSignal)?
    private var pendingLinks: [ExternalLink] = []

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
            // A modal alert under the wallpaper would block the hidden tour forever.
            if HiddenTour.isEnabled {
                FileHandle.standardError.write(Data("Keystone cannot open its database: \(error)\n".utf8))
                exit(1)
            }
            let alert = NSAlert()
            alert.messageText = "Keystone cannot open its database"
            alert.informativeText = "\(error)"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        FaviconCache.shared.keepIcons(in: dataDirectory.appendingPathComponent("Favicons"))
        // Profiles must be direct children of CEF's root_cache_path (main.swift),
        // or CEF refuses them and falls back to its default profile.
        let tourFolder = UITour.folder
        let shell = Shell(store: store, engine: engine,
                          engineStorageRoot: dataDirectory.appendingPathComponent("Engine"))
        self.shell = shell
        let features = AppFeatures(dataDirectory: dataDirectory)
        features.install(into: shell.registry)
        updates = Updates.start(in: shell.registry, saveState: { await shell.tabManager.saveNow() })
        let incognito = IncognitoController(main: shell, sharedCommandIDs: AppFeatures.sharedCommandIDs,
                                            installFeatures: features.installIncognito)
        shell.rebuildMenu()
        installTerminationHandler()
        shell.openExternal(pendingLinks)  // held by the shell until its window is up
        pendingLinks = []
        // URLs on the command line open as tabs (`Keystone https://example.com`).
        let launchURLs = CommandLine.arguments.dropFirst()
            .compactMap(URL.init(string:))
            .filter { ["http", "https", "file"].contains($0.scheme ?? "") }
        Task {
            if let tourFolder {
                // Visual review: made-up data, never take focus from the person at the Mac.
                try? await UITour.seed(store)
                await shell.showWindow()
                await UITour(folder: tourFolder, shell: shell, incognito: incognito).run()
                return
            }
            await shell.showWindow()
            for url in launchURLs { await shell.tabManager.openTab(url) }
            NSApp.activate()
        }
    }

    /// Links and .html files opened from other apps (Keystone is a URL handler).
    /// Links that arrive during launch wait until the store and window are ready.
    func application(_ application: NSApplication, open urls: [URL]) {
        let source = Self.senderBundleID()
        let links = urls.filter { ["http", "https", "file"].contains($0.scheme ?? "") }
            .map { ExternalLink(url: $0, sourceBundleID: source) }
        guard let shell else {
            pendingLinks += links
            return
        }
        shell.openExternal(links)
    }

    /// The app that sent the current open-URL Apple Event, if any.
    private static func senderBundleID() -> String? {
        let event = NSAppleEventManager.shared().currentAppleEvent
        guard let pid = event?.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value, pid > 0 else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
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
