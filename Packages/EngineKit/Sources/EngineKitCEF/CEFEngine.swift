import AppKit
import CEFBridge
@_exported import EngineKit
import os
@_exported import Passkeys

/// The real engine: Chromium through CEF. One per process.
///
/// Launch sequence (in the app's `main.swift`, before anything touches `NSApp`):
///
/// ```swift
/// CEFEngine.bootstrapApplication()          // installs the CEF-aware NSApplication
/// try CEFEngine.shared.start(config)
/// NSApp.delegate = appDelegate
/// CEFEngine.shared.runMessageLoop()         // returns after quit
/// CEFEngine.shared.finishShutdown()
/// ```
///
/// Quitting (`NSApp.terminate`) closes every browser, then ends the loop.
@MainActor
public final class CEFEngine: Engine {
    public static let shared = CEFEngine()

    /// Answers pages' passkey requests; nil turns passkeys off. Set before `start(_:)`.
    public var passkeyAuthorizer: (any PasskeyAuthorizing)? = SystemPasskeyAuthorizer.ifEntitled()
    struct ActivePasskey {
        let tabID: TabID
        let identifier: Int
        let task: Task<Void, Never>
    }
    var activePasskey: ActivePasskey?

    private var profiles: [String: CEFProfile] = [:]
    /// Kept apart from `profiles`: an id used by both must never give a private page a saved profile.
    private var incognitoProfiles: [String: CEFProfile] = [:]
    private var started = false
    /// A crash or force quit loses cookies not yet on disk, which signs people out.
    private static let cookieFlushInterval: TimeInterval = 5
    private var cookieFlushTimer: Timer?
    nonisolated let tabRegistry = TabRegistry()

    private init() {}

    /// Creates the NSApplication subclass CEF requires. Call first thing in main.swift.
    @discardableResult
    public static func bootstrapApplication() -> Bool {
        KSEngine.bootstrapApplication()
    }

    public var versionDescription: String { KSEngine.versionString() }

    public var isRunning: Bool { KSEngine.isRunning() }

    /// Number of live CEF browsers (tabs, popups, DevTools windows).
    public var liveBrowserCount: Int { KSEngine.liveBrowserCount() }

    public func start(_ config: EngineConfig) throws {
        guard !started else { throw EngineError.alreadyStarted }
        let root = try Self.canonicalDirectory(config.rootStorageURL)
        let settings = KSEngineSettings()
        settings.passkeysEnabled = passkeyAuthorizer != nil
        settings.rootCachePath = root.path
        settings.logFilePath = (config.logFileURL ?? root.appendingPathComponent("engine.log")).path
        settings.userAgentProduct = config.userAgentProduct
        settings.remoteDebuggingPort = config.remoteDebuggingPort ?? 0
        settings.useMockKeychain = config.useMockKeychain
        settings.sandboxed = config.sandboxed
        settings.extensionPaths = config.extensionPaths.map(\.path)
        let code = KSEngine.start(withArgc: CommandLine.argc, argv: CommandLine.unsafeArgv, settings: settings)
        guard code == 0 else { throw EngineError.startFailed(exitCode: code) }
        started = true
        startFlushingCookies()
    }

    /// Creates the directory and resolves symlinks (/var → /private/var): CEF
    /// compares profile paths against the root after resolving them.
    nonisolated static func canonicalDirectory(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // Not resolvingSymlinksInPath(): it maps /private/var back to /var.
        guard let resolved = realpath(url.path, nil) else { return url }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    /// Runs Chromium's message loop (which runs the NSApplication). Blocks until quit.
    public func runMessageLoop() {
        KSEngine.runMessageLoop()
    }

    /// Closes every tab, then ends the message loop. `NSApp.terminate(_:)` does the same.
    public func shutdown() async {
        KSEngine.requestQuit()
    }

    /// Releases CEF after `runMessageLoop()` returned.
    public func finishShutdown() {
        cookieFlushTimer?.invalidate()
        cookieFlushTimer = nil
        profiles.removeAll()
        incognitoProfiles.removeAll()
        KSEngine.shutdown()
    }

    private func startFlushingCookies() {
        let timer = Timer(timeInterval: Self.cookieFlushInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.profiles.values.forEach { $0.ksProfile.flushCookies() }
            }
        }
        timer.tolerance = 1
        // Common modes: keep saving while a menu, drag or alert is tracking.
        RunLoop.main.add(timer, forMode: .common)
        cookieFlushTimer = timer
    }

    /// Called just before quitting starts (save state here).
    public var willQuit: (() -> Void)? {
        get { KSEngine.willQuitHandler }
        set { KSEngine.willQuitHandler = newValue }
    }

    public func makeProfile(id: String, storageURL: URL) -> any EngineProfile {
        cefProfile(id: id, storageURL: storageURL)
    }

    /// Typed variant of `makeProfile`.
    public func cefProfile(id: String, storageURL: URL) -> CEFProfile {
        if let existing = profiles[id] { return existing }
        let profile = CEFProfile(id: id, storageURL: storageURL, engine: self)
        profiles[id] = profile
        return profile
    }

    public func makeIncognitoProfile(id: String) -> any EngineProfile {
        cefIncognitoProfile(id: id)
    }

    /// Typed variant of `makeIncognitoProfile`.
    public func cefIncognitoProfile(id: String) -> CEFProfile {
        if let existing = incognitoProfiles[id] { return existing }
        let profile = CEFProfile(id: id, storageURL: nil, engine: self)
        incognitoProfiles[id] = profile
        return profile
    }

    /// Tabs still closing keep the profile, and Chromium's context, alive until they are done.
    public func discardProfile(id: String) { incognitoProfiles[id] = nil }

    public var requestFilter: (any RequestFilter)? {
        didSet { installRequestFilter() }
    }

    private func installRequestFilter() {
        guard let filter = requestFilter else {
            KSEngine.setRequestFilter(nil)
            return
        }
        let registry = tabRegistry
        KSEngine.setRequestFilter { url, type, initiator, browserID in
            guard let url = URL(string: url) else { return false }
            let request = FilterRequest(url: url, resourceType: ResourceType(cefResourceType: type),
                                        initiator: initiator, tabID: registry.tab(forBrowser: browserID))
            return filter.decide(request) == .block
        }
    }

    /// Every open tab across profiles.
    public var allTabs: [CEFTab] { (Array(profiles.values) + incognitoProfiles.values).flatMap(\.tabs) }
}

/// browser ID → TabID, readable from CEF's IO thread.
final class TabRegistry: Sendable {
    private let map = OSAllocatedUnfairLock(initialState: [Int: TabID]())

    func set(_ tab: TabID?, forBrowser browserID: Int) {
        map.withLock { $0[browserID] = tab }
    }

    func tab(forBrowser browserID: Int) -> TabID? {
        map.withLock { $0[browserID] }
    }
}

extension ResourceType {
    /// Maps CEF's cef_resource_type_t.
    init(cefResourceType value: Int) {
        self = Self.cefTable[value] ?? .other
    }

    private static let cefTable: [Int: ResourceType] = [
        0: .mainFrame, 19: .mainFrame, 1: .subFrame, 20: .subFrame, 2: .stylesheet, 3: .script, 4: .image,
        5: .font, 7: .object, 17: .object, 8: .media, 9: .worker, 10: .worker, 15: .worker, 11: .prefetch,
        12: .favicon, 13: .xhr, 14: .ping, 16: .cspReport,
    ]
}
