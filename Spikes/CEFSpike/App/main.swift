import AppKit

// CEF must initialise before anything touches NSApp, and its message loop
// (which runs -[NSApp run]) owns the main thread until quit.
guard CEFBridge.start(withArgc: CommandLine.argc, argv: CommandLine.unsafeArgv) else {
    exit(1)
}

let delegate = SpikeAppDelegate()
NSApp.delegate = delegate
CEFBridge.runMessageLoop()
CEFBridge.shutdown()
exit(delegate.exitCode)
