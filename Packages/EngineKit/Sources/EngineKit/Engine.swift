import Foundation

/// The browser engine as the rest of Keystone sees it.
///
/// Two implementations exist: `CEFEngine` (product `EngineKitCEF`, real Chromium)
/// and `FakeEngine` (this module, in-memory, for tests and UI work without CEF).
/// Feature modules depend only on these protocols.
///
/// Lifecycle: `start(_:)` once at launch, before any profile or tab exists;
/// `shutdown()` once at quit, after which the engine cannot be restarted.
@MainActor
public protocol Engine: AnyObject {
    /// Human-readable engine description, e.g. "Chromium 158.0.8127.108 (CEF 158.0.7)".
    var versionDescription: String { get }

    /// Starts the engine. Throws if it is already running or failed to start.
    func start(_ config: EngineConfig) throws

    /// Closes every tab and stops the engine. Safe to call more than once.
    func shutdown() async

    /// Creates (or opens) a profile whose cookies, storage and cache live in
    /// `storageURL`, which must be inside `EngineConfig.rootStorageURL`.
    /// Calling it twice with the same `id` returns the same profile.
    func makeProfile(id: String, storageURL: URL) -> any EngineProfile

    /// A profile whose cookies, storage and cache live only in memory.
    /// Calling it twice with the same `id` returns the same profile. Never a saved
    /// one: a `makeProfile` profile with this `id` is a different profile.
    func makeIncognitoProfile(id: String) -> any EngineProfile

    /// Forgets the in-memory profile with this `id`: the next one is new. Its data is
    /// freed once its tabs have closed. A saved profile with the same `id` stays.
    func discardProfile(id: String)

    /// Optional filter consulted for every network request (see `RequestFilter`).
    /// Replaceable at any time; `nil` allows everything.
    var requestFilter: (any RequestFilter)? { get set }
}

public struct EngineConfig: Sendable, Equatable {
    /// Directory that contains every profile's storage.
    public var rootStorageURL: URL
    /// Engine log file, or `nil` for the default (inside `rootStorageURL`).
    public var logFileURL: URL?
    /// Replaces the `Chrome/<version>` token in the default user agent. Leave `nil`
    /// for web content: sites use that token to detect Chromium.
    public var userAgentProduct: String?
    /// Chrome DevTools remote-debugging port, `nil` to disable.
    public var remoteDebuggingPort: Int?
    /// Use a throwaway keychain instead of the login keychain (tests, demos).
    public var useMockKeychain: Bool
    /// Run helpers inside Chromium's process sandbox.
    public var sandboxed: Bool
    /// Unpacked Chrome extensions to load into every profile. Read once at start;
    /// paths must not contain a comma (Chromium's list separator).
    public var extensionPaths: [URL]

    public init(
        rootStorageURL: URL,
        logFileURL: URL? = nil,
        userAgentProduct: String? = nil,
        remoteDebuggingPort: Int? = nil,
        useMockKeychain: Bool = false,
        sandboxed: Bool = true,
        extensionPaths: [URL] = []
    ) {
        self.rootStorageURL = rootStorageURL
        self.logFileURL = logFileURL
        self.userAgentProduct = userAgentProduct
        self.remoteDebuggingPort = remoteDebuggingPort
        self.useMockKeychain = useMockKeychain
        self.sandboxed = sandboxed
        self.extensionPaths = extensionPaths
    }
}

public enum EngineError: Error, Equatable, Sendable {
    case alreadyStarted
    case notStarted
    case startFailed(exitCode: Int32)
    case tabClosed
    case javaScript(String)
    case devTools(String)
    case unsupported(String)
}
