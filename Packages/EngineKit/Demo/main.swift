import AppKit
import EngineKitCEF

// EngineKitDemo: one window, one real tab, every engine event logged to stdout.
//   EngineKitDemo [url]                 interactive
//   EngineKitDemo --integration-test    runs IntegrationTest against fixture.html, exits 0/1
//     (scripts/engine-test.sh also passes --test-type, which turns off Chromium's 10 s Mac
//      teardown watchdog; without it a slow teardown on a busy machine exits 2)
let arguments = CommandLine.arguments
let integration = arguments.contains("--integration-test")

CEFEngine.bootstrapApplication()
let engine = CEFEngine.shared
let storage = integration
    ? FileManager.default.temporaryDirectory.appendingPathComponent("EngineKitDemo-\(ProcessInfo.processInfo.processIdentifier)")
    : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("EngineKitDemo")
do {
    try engine.start(EngineConfig(rootStorageURL: storage, userAgentProduct: "EngineKitDemo/0.1",
                                  useMockKeychain: true))
} catch EngineError.startFailed(let code) where code > 0 {
    exit(code)  // not the browser process (should not happen: helpers have their own main)
} catch {
    FileHandle.standardError.write(Data("EngineKitDemo: engine failed to start: \(error)\n".utf8))
    exit(1)
}

let delegate = DemoAppDelegate(engine: engine, storage: storage, integration: integration)
NSApp.delegate = delegate
NSApp.setActivationPolicy(.regular)
engine.runMessageLoop()
engine.finishShutdown()
if integration { try? FileManager.default.removeItem(at: storage) }
exit(delegate.exitCode)
