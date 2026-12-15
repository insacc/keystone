import AppKit
import EngineKitCEF
import Protection

// Programmatic entry point: no storyboard, no nib. Top-level code runs on the main actor.
//
// Chromium (CEF) owns the run loop: install its NSApplication subclass before
// anything touches NSApp, start the engine, then run CEF's message loop, which
// runs NSApplication. Quitting closes every browser before the loop returns.
CEFEngine.bootstrapApplication()
let engine = CEFEngine.shared
// KEYSTONE_DATA_DIR points a run at a scratch profile (tests, manual QA).
let dataDirectory = ProcessInfo.processInfo.environment["KEYSTONE_DATA_DIR"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Keystone")
let engineStorage = dataDirectory.appendingPathComponent("Engine")
// Chromium reads extensions only while starting; also clears out removed ones.
let extensionPaths = ExtensionLibrary(dataDirectory: dataDirectory).prepareForLaunch()
do {
    // Mock keychain until signing is set up: the real one prompts for
    // "Chromium Safe Storage" on every ad-hoc-signed build.
    try engine.start(EngineConfig(rootStorageURL: engineStorage, userAgentProduct: "Keystone/0.1",
                                  useMockKeychain: true, extensionPaths: extensionPaths))
} catch {
    FileHandle.standardError.write(Data("Keystone: engine failed to start: \(error)\n".utf8))
    exit(1)
}

let app = NSApplication.shared
let delegate = AppDelegate(engine: engine, dataDirectory: dataDirectory)
app.delegate = delegate
app.setActivationPolicy(.regular)
engine.runMessageLoop()
engine.finishShutdown()
