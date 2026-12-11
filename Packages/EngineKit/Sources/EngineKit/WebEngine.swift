/// The browser engine as the rest of Keystone sees it.
///
/// Everything outside EngineKit talks to Chromium through protocols declared in
/// this module. Phase 2 defines the real surface (engine lifecycle, page views,
/// navigation, delegates); Phase 0 only reserves the module and its entry type.
@MainActor
public protocol WebEngine: AnyObject {
    /// Human-readable engine description, e.g. "Chromium 158.0.8127.108 (CEF 158.0.7)".
    var versionDescription: String { get }
}

/// Stand-in used until the CEF-backed engine lands.
@MainActor
public final class PlaceholderEngine: WebEngine {
    public init() {}

    public var versionDescription: String {
        "No engine (Phase 0 placeholder)"
    }
}
