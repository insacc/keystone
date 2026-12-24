import AppKit

/// Stable identifier of a tab for its whole life, including unload/restore.
public struct TabID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: UUID
    public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
    public var description: String { rawValue.uuidString }
}

public struct TabOptions: Sendable, Equatable {
    /// Reuse this identifier (e.g. when restoring a persisted tab).
    public var id: TabID?
    /// Start throttled, as a background tab. Call `setHidden(false)` when shown.
    public var startsHidden: Bool
    /// Initial zoom factor (1.0 = 100%).
    public var zoomFactor: Double

    public init(id: TabID? = nil, startsHidden: Bool = false, zoomFactor: Double = 1.0) {
        self.id = id
        self.startsHidden = startsHidden
        self.zoomFactor = zoomFactor
    }
}

/// Everything observable about a tab. Value type: compare snapshots to diff.
public struct TabState: Sendable, Equatable {
    public var url: URL?
    public var title: String
    public var faviconURL: URL?
    /// Encoded image data for the favicon (PNG/ICO/SVG as served), when known.
    public var faviconData: Data?
    public var isLoading: Bool
    /// 0...1 while loading.
    public var progress: Double
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var isAudible: Bool
    public var isMuted: Bool
    public var hasVideoPlaying: Bool
    public var isCrashed: Bool
    /// True after `unload()` until `restore()`.
    public var isUnloaded: Bool
    public var isFullscreen: Bool
    /// Zoom factor, 1.0 = 100%.
    public var zoomFactor: Double

    public init(
        url: URL? = nil, title: String = "", faviconURL: URL? = nil, faviconData: Data? = nil,
        isLoading: Bool = false, progress: Double = 0, canGoBack: Bool = false, canGoForward: Bool = false,
        isAudible: Bool = false, isMuted: Bool = false, hasVideoPlaying: Bool = false, isCrashed: Bool = false,
        isUnloaded: Bool = false, isFullscreen: Bool = false, zoomFactor: Double = 1.0
    ) {
        self.url = url
        self.title = title
        self.faviconURL = faviconURL
        self.faviconData = faviconData
        self.isLoading = isLoading
        self.progress = progress
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.isAudible = isAudible
        self.isMuted = isMuted
        self.hasVideoPlaying = hasVideoPlaying
        self.isCrashed = isCrashed
        self.isUnloaded = isUnloaded
        self.isFullscreen = isFullscreen
        self.zoomFactor = zoomFactor
    }

    /// Favicon decoded for display, if any.
    @MainActor public var favicon: NSImage? { faviconData.flatMap(NSImage.init(data:)) }
}

public struct FindResult: Sendable, Equatable {
    public var matchCount: Int
    /// 1-based index of the highlighted match, 0 when none.
    public var activeMatch: Int
    public init(matchCount: Int, activeMatch: Int) {
        self.matchCount = matchCount
        self.activeMatch = activeMatch
    }
}

public enum EditCommand: String, Sendable, CaseIterable {
    case undo, redo, cut, copy, paste, pasteAndMatchStyle, delete, selectAll
}

/// Handle for injected CSS; pass back to `removeCSS(_:)`.
public struct CSSKey: Hashable, Sendable {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
}

/// One page in a tab's own back list.
public struct NavigationEntry: Sendable, Equatable, Identifiable {
    /// The engine's identifier for the entry; only meaningful for the tab it came from.
    public let id: Int
    public let url: URL
    /// May be empty.
    public let title: String

    public init(id: Int, url: URL, title: String) {
        self.id = id
        self.url = url
        self.title = title
    }
}

/// A step through a tab's history.
public enum HistoryDirection: Sendable {
    case back, forward
}

/// One web page: a view to put on screen, navigation, state and page actions.
@MainActor
public protocol EngineTab: AnyObject {
    var id: TabID { get }
    var profile: any EngineProfile { get }

    /// The view that shows the page. Stays the same object for the tab's life
    /// (also across unload/restore); size it with Auto Layout or frames.
    var view: NSView { get }

    var state: TabState { get }
    /// A new stream that yields the current state, then every change. Each call
    /// makes an independent stream; it finishes when the tab closes.
    func stateUpdates() -> AsyncStream<TabState>

    var delegate: (any EngineTabDelegate)? { get set }

    // Navigation
    func load(_ url: URL)
    func goBack()
    func goForward()
    /// The page `goBack()` or `goForward()` would lead to, without going there.
    /// Nil when there is none.
    func historyURL(_ direction: HistoryDirection) -> URL?
    /// The pages behind the current one, nearest first. Empty when there are none.
    func backHistory() async -> [NavigationEntry]
    /// Goes straight to an entry from `backHistory()`. No-op if it no longer exists.
    func goBack(to entry: NavigationEntry)
    func reload(ignoringCache: Bool)
    func stop()

    // Find in page
    /// Highlights matches and returns the count once the search settles.
    /// Calling again with the same text moves to the next/previous match.
    func find(_ text: String, forward: Bool, matchCase: Bool) async -> FindResult
    func stopFind(clearSelection: Bool)

    // Page actions
    func setZoom(_ factor: Double)
    /// Evaluates `script` in the main frame and returns its JSON-compatible result
    /// (String, NSNumber, Bool, [Any], [String: Any], NSNull) or nil for undefined.
    /// Promises are awaited. `userGesture: true` runs it as if the user clicked.
    func executeJavaScript(_ script: String, userGesture: Bool) async throws -> Any?
    /// Adds CSS to the current page and every later page load in this tab.
    func insertCSS(_ css: String) async throws -> CSSKey
    func removeCSS(_ key: CSSKey) async
    /// Image of the visible page, or of `rect` (in view coordinates, top-left origin).
    func takeSnapshot(rect: CGRect?) async -> NSImage?
    /// Opens DevTools docked in the tab, or focuses it if already open.
    func showDevTools()
    /// Closes DevTools if open for this tab, else opens it like `showDevTools()`.
    func toggleDevTools()
    func print()
    /// Editing commands on the focused frame (menus, context menus).
    func perform(_ command: EditCommand)
    func setMuted(_ muted: Bool)
    /// Toggles picture-in-picture for the largest video on the page.
    func requestPictureInPicture() async throws
    /// Tells the engine whether the view is visible (throttles hidden tabs).
    func setHidden(_ hidden: Bool)

    // Memory
    /// Frees the page's processes but keeps the tab (URL, title, favicon, view).
    func unload()
    /// Reloads an unloaded tab at its last URL. No-op if not unloaded.
    func restore()

    /// Closes the tab for good. The state stream finishes; the delegate gets `tabDidClose`.
    func close()
}

public extension EngineTab {
    func reload() { reload(ignoringCache: false) }
    func executeJavaScript(_ script: String) async throws -> Any? {
        try await executeJavaScript(script, userGesture: false)
    }
    func takeSnapshot() async -> NSImage? { await takeSnapshot(rect: nil) }
}
