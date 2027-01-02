import AppKit
import EngineKitCEF

// EngineKitDemo: one window, one real tab, every engine event logged to stdout.
//   EngineKitDemo [url]                 interactive
//   EngineKitDemo --integration-test    runs IntegrationTest against fixture.html, exits 0/1
//     (scripts/engine-test.sh also passes --test-type, which turns off Chromium's 10 s Mac
//      teardown watchdog; without it a slow teardown on a busy machine exits 2)
let arguments = CommandLine.arguments
#if KEYSTONE_H264_PROBE
let probe = H264Probe.enabled
if probe { H264Probe.begin() }
#else
let probe = false
#endif
let integration = !probe && arguments.contains("--integration-test")

// Exercise a blocked main thread in isolation, before creating any windows or starting CEF.
if integration && arguments.contains(QuitDeadline.probeArgument) {
    QuitDeadline.arm()
    if arguments.contains(QuitDeadline.failedRunArgument) {
        // The loop returned with a failed check, then CEF teardown blocked.
        QuitDeadline.disarmOnSuccess(exitCode: 1)
    }
    Thread.sleep(forTimeInterval: 5)
    _exit(0)
}

CEFEngine.bootstrapApplication()
let engine = CEFEngine.shared
if integration { engine.passkeyAuthorizer = StubPasskeyAuthorizer() }
if probe { NSApp.setActivationPolicy(.prohibited) }
let storage = integration || probe
    ? FileManager.default.temporaryDirectory.appendingPathComponent("EngineKitDemo-\(ProcessInfo.processInfo.processIdentifier)")
    : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("EngineKitDemo")
var extensionPaths: [URL] = []
do {
    if integration { extensionPaths.append(try makeWindowExtension()) }
    try engine.start(EngineConfig(rootStorageURL: storage, userAgentProduct: "EngineKitDemo/0.1",
                                  useMockKeychain: true, extensionPaths: extensionPaths))
} catch EngineError.startFailed(let code) where code > 0 && !probe {
    exit(code)  // not the browser process (should not happen: helpers have their own main)
} catch {
#if KEYSTONE_H264_PROBE
    if probe {
        try? FileManager.default.removeItem(at: storage)
        H264Probe.finish(2, ["reason": String(describing: error)])
    }
#endif
    FileHandle.standardError.write(Data("EngineKitDemo: engine failed to start: \(error)\n".utf8))
    exit(1)
}

let delegate = DemoAppDelegate(engine: engine, storage: storage, integration: integration)
NSApp.delegate = delegate
if !probe { NSApp.setActivationPolicy(.regular) }
engine.runMessageLoop()
if integration { QuitDeadline.disarmOnSuccess(exitCode: delegate.exitCode) }
engine.finishShutdown()
if integration || probe {
    for folder in extensionPaths + [storage] { try? FileManager.default.removeItem(at: folder) }
}
#if KEYSTONE_H264_PROBE
if probe {
    guard let result = H264Probe.result else { H264Probe.finish(2, ["reason": "no renderer result"]) }
    H264Probe.finish(delegate.exitCode, result)
}
#endif
exit(delegate.exitCode)
