import AppKit
import EngineKitCEF
import Protection

// Programmatic entry point: no storyboard, no nib. Top-level code runs on the main actor.
//
// Chromium (CEF) owns the run loop: install its NSApplication subclass before
// anything touches NSApp, start the engine, then run CEF's message loop, which
// runs NSApplication. Quitting closes every browser before the loop returns.
//
// Hidden UI tour: replace AppKit's window ordering before any window can exist.
HiddenTour.install()
CEFEngine.bootstrapApplication()
let engine = CEFEngine.shared
// KEYSTONE_DATA_DIR points a run at a scratch profile (tests, manual QA).
let dataDirectory = ProcessInfo.processInfo.environment["KEYSTONE_DATA_DIR"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Keystone")
let engineStorage = dataDirectory.appendingPathComponent("Engine")
// Chromium reads extensions only while starting; also clears out removed ones.
let extensionPaths = ExtensionLibrary(dataDirectory: dataDirectory).prepareForLaunch()
// Remote control (Settings › Remote Control): Chromium opens the DevTools port, on
// 127.0.0.1 only, while starting. Off unless the person turned it on.
let remoteDebuggingPort = RemoteControlStore(dataDirectory: dataDirectory).load().launchPort
do {
    // Mock keychain until signing is set up: the real one prompts for
    // "Chromium Safe Storage" on every ad-hoc-signed build.
    try engine.start(EngineConfig(rootStorageURL: engineStorage, remoteDebuggingPort: remoteDebuggingPort,
                                  useMockKeychain: true, extensionPaths: extensionPaths))
} catch {
    FileHandle.standardError.write(Data("Keystone: engine failed to start: \(error)\n".utf8))
    exit(1)
}

let app = NSApplication.shared
let delegate = AppDelegate(engine: engine, dataDirectory: dataDirectory)
app.delegate = delegate
// Hidden UI tour: no Dock icon, no menu bar. Set before the message loop finishes launching.
applyStartupPolicy(to: app)
engine.runMessageLoop()
engine.finishShutdown()

@MainActor
func applyStartupPolicy(to application: NSApplication) {
    application.setActivationPolicy(HiddenTour.isEnabled ? .accessory : .regular)
}
