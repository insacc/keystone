import AppKit

/// Everything a tab asks of, or reports to, the app. All methods run on the main
/// actor and have default implementations, so conformers implement only what they need.
@MainActor
public protocol EngineTabDelegate: AnyObject {
    /// target=_blank links, window.open of a real URL without popup features, ⌘/middle-click.
    /// The engine does not open anything; the app creates the tab.
    func tab(_ tab: any EngineTab, wantsNewTab url: URL, disposition: NewTabDisposition, userGesture: Bool)

    /// A window.open with popup features (OAuth and payment flows), or a blank window.open
    /// ('' or about:blank) that the opener navigates or writes into itself. The engine has
    /// already created `popup`, which keeps `window.opener`; the app shows its view
    /// (e.g. in a panel) and closes it when the page calls window.close().
    func tab(_ tab: any EngineTab, didOpenPopup popup: any EngineTab, request: PopupRequest)

    /// Every main-frame navigation (including redirects) before it starts.
    /// Hook for Peek, Air Traffic Control and external-scheme handling.
    func tab(_ tab: any EngineTab, shouldNavigate request: NavigationRequest) -> NavigationDecision

    /// Right-click. Return an NSMenu to show it (the engine pops it up at the
    /// click location), or nil for no menu. Items can call `EngineTab.perform(_:)`
    /// for copy/paste and friends.
    func tab(_ tab: any EngineTab, contextMenuFor params: ContextMenuParams) -> NSMenu?

    /// Not called when `EngineProfile.permissions` already has a decision.
    /// Return nil to deny without remembering.
    func tab(_ tab: any EngineTab, permissionRequest request: PermissionRequest) async -> PermissionDecision?

    /// Where to save a download; nil cancels it. Default: ~/Downloads/<suggestedName>.
    func tab(_ tab: any EngineTab, destinationForDownload download: any EngineDownload) -> URL?
    /// Progress and completion; the same `EngineDownload` object every time.
    func tab(_ tab: any EngineTab, downloadDidUpdate download: any EngineDownload)

    /// HTTP auth (basic/digest) and proxy auth. nil cancels.
    func tab(_ tab: any EngineTab, authChallenge challenge: AuthChallenge) async -> Credentials?
    /// alert / confirm / prompt / beforeunload. Return nil to use the engine's own sheet.
    func tab(_ tab: any EngineTab, javaScriptDialog dialog: JavaScriptDialog) async -> JavaScriptDialogResult?
    /// <input type=file>. Return nil to use the engine's own open panel; [] cancels.
    func tab(_ tab: any EngineTab, fileChooser request: FileChooserRequest) async -> [URL]?

    func tab(_ tab: any EngineTab, fullscreenChanged isFullscreen: Bool)
    func tab(_ tab: any EngineTab, renderProcessGone reason: RenderProcessGoneReason)
    func tab(_ tab: any EngineTab, consoleMessage message: ConsoleMessage)
    func tab(_ tab: any EngineTab, mediaSessionChanged session: MediaSessionInfo?)
    /// The user asked to see this tab from outside its page (picture-in-picture's "Back to tab").
    func tabDidRequestActivation(_ tab: any EngineTab)
    func tabDidClose(_ tab: any EngineTab)
}

public extension EngineTabDelegate {
    func tab(_ tab: any EngineTab, wantsNewTab url: URL, disposition: NewTabDisposition, userGesture: Bool) {}
    func tab(_ tab: any EngineTab, didOpenPopup popup: any EngineTab, request: PopupRequest) {}
    func tab(_ tab: any EngineTab, shouldNavigate request: NavigationRequest) -> NavigationDecision { .allow }
    func tab(_ tab: any EngineTab, contextMenuFor params: ContextMenuParams) -> NSMenu? { nil }
    func tab(_ tab: any EngineTab, permissionRequest request: PermissionRequest) async -> PermissionDecision? { nil }
    func tab(_ tab: any EngineTab, destinationForDownload download: any EngineDownload) -> URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
            .appendingPathComponent(download.suggestedFileName)
    }
    func tab(_ tab: any EngineTab, downloadDidUpdate download: any EngineDownload) {}
    func tab(_ tab: any EngineTab, authChallenge challenge: AuthChallenge) async -> Credentials? { nil }
    func tab(_ tab: any EngineTab, javaScriptDialog dialog: JavaScriptDialog) async -> JavaScriptDialogResult? { nil }
    func tab(_ tab: any EngineTab, fileChooser request: FileChooserRequest) async -> [URL]? { nil }
    func tab(_ tab: any EngineTab, fullscreenChanged isFullscreen: Bool) {}
    func tab(_ tab: any EngineTab, renderProcessGone reason: RenderProcessGoneReason) {}
    func tab(_ tab: any EngineTab, consoleMessage message: ConsoleMessage) {}
    func tab(_ tab: any EngineTab, mediaSessionChanged session: MediaSessionInfo?) {}
    func tabDidRequestActivation(_ tab: any EngineTab) {}
    func tabDidClose(_ tab: any EngineTab) {}
}

// MARK: - Event types

public enum NewTabDisposition: String, Sendable, Hashable {
    case foreground
    case background
    case newWindow
}

public struct PopupRequest: Sendable, Equatable {
    public var url: URL?
    public var userGesture: Bool
    /// Size the page asked for, if any.
    public var requestedFrame: CGRect?
    public init(url: URL?, userGesture: Bool, requestedFrame: CGRect?) {
        self.url = url
        self.userGesture = userGesture
        self.requestedFrame = requestedFrame
    }
}

public struct NavigationRequest: Sendable, Equatable {
    public var url: URL
    public var isRedirect: Bool
    public var userGesture: Bool
    public init(url: URL, isRedirect: Bool, userGesture: Bool) {
        self.url = url
        self.isRedirect = isRedirect
        self.userGesture = userGesture
    }
}

public enum NavigationDecision: Sendable, Equatable {
    case allow
    case cancel
    /// Cancel here and ask the app to open the URL in a new tab instead.
    case openInNewTab(NewTabDisposition)
}

public struct ContextMenuParams: Sendable, Equatable {
    /// Click location in the tab view's coordinates (top-left origin).
    public var location: CGPoint
    public var pageURL: URL?
    public var frameURL: URL?
    public var linkURL: URL?
    public var linkText: String?
    public var mediaKind: MediaKind
    public var mediaURL: URL?
    public var selectionText: String
    public var isEditable: Bool
    public var canCopy: Bool
    public var canPaste: Bool
    public var canCut: Bool
    public var misspelledWord: String?
    public var spellingSuggestions: [String]

    public enum MediaKind: String, Sendable, Hashable {
        case none, image, video, audio, canvas, file, plugin
    }

    public init(location: CGPoint, pageURL: URL? = nil, frameURL: URL? = nil, linkURL: URL? = nil,
                linkText: String? = nil, mediaKind: MediaKind = .none, mediaURL: URL? = nil,
                selectionText: String = "", isEditable: Bool = false, canCopy: Bool = false,
                canPaste: Bool = false, canCut: Bool = false, misspelledWord: String? = nil,
                spellingSuggestions: [String] = []) {
        self.location = location
        self.pageURL = pageURL
        self.frameURL = frameURL
        self.linkURL = linkURL
        self.linkText = linkText
        self.mediaKind = mediaKind
        self.mediaURL = mediaURL
        self.selectionText = selectionText
        self.isEditable = isEditable
        self.canCopy = canCopy
        self.canPaste = canPaste
        self.canCut = canCut
        self.misspelledWord = misspelledWord
        self.spellingSuggestions = spellingSuggestions
    }
}

public struct PermissionRequest: Sendable, Equatable {
    public var origin: String
    public var kinds: Set<PermissionKind>
    public init(origin: String, kinds: Set<PermissionKind>) {
        self.origin = origin
        self.kinds = kinds
    }
}

public enum DownloadStatus: String, Sendable, Hashable {
    case inProgress, paused, complete, canceled, interrupted
}

@MainActor
public protocol EngineDownload: AnyObject {
    var id: UInt32 { get }
    var url: URL? { get }
    var suggestedFileName: String { get }
    var mimeType: String { get }
    /// Final path once a destination was chosen.
    var destination: URL? { get }
    var receivedBytes: Int64 { get }
    /// -1 when unknown.
    var totalBytes: Int64 { get }
    var bytesPerSecond: Int64 { get }
    var status: DownloadStatus { get }
    func cancel()
    func pause()
    func resume()
}

public struct AuthChallenge: Sendable, Equatable {
    public var host: String
    public var port: Int
    public var realm: String?
    public var scheme: String
    public var isProxy: Bool
    public init(host: String, port: Int, realm: String?, scheme: String, isProxy: Bool) {
        self.host = host
        self.port = port
        self.realm = realm
        self.scheme = scheme
        self.isProxy = isProxy
    }
}

public struct Credentials: Sendable, Equatable {
    public var user: String
    public var password: String
    public init(user: String, password: String) {
        self.user = user
        self.password = password
    }
}

public struct JavaScriptDialog: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case alert, confirm, prompt, beforeUnload
    }
    public var kind: Kind
    public var origin: String
    public var message: String
    public var defaultPromptText: String
    /// For `.beforeUnload`: the page is being reloaded rather than closed.
    public var isReload: Bool
    public init(kind: Kind, origin: String, message: String, defaultPromptText: String = "", isReload: Bool = false) {
        self.kind = kind
        self.origin = origin
        self.message = message
        self.defaultPromptText = defaultPromptText
        self.isReload = isReload
    }
}

public struct JavaScriptDialogResult: Sendable, Equatable {
    public var accepted: Bool
    public var promptText: String?
    public init(accepted: Bool, promptText: String? = nil) {
        self.accepted = accepted
        self.promptText = promptText
    }
}

public struct FileChooserRequest: Sendable, Equatable {
    public enum Mode: String, Sendable {
        case open, openMultiple, openFolder, save
    }
    public var mode: Mode
    public var title: String
    public var defaultPath: String
    /// MIME types and extensions from the input's accept attribute.
    public var acceptTypes: [String]
    public init(mode: Mode, title: String, defaultPath: String, acceptTypes: [String]) {
        self.mode = mode
        self.title = title
        self.defaultPath = defaultPath
        self.acceptTypes = acceptTypes
    }
}

public enum RenderProcessGoneReason: String, Sendable, Hashable {
    case crashed, killed, outOfMemory, launchFailed, abnormal, other
}

public struct ConsoleMessage: Sendable, Equatable {
    public enum Level: String, Sendable {
        case verbose, info, warning, error
    }
    public var level: Level
    public var message: String
    public var source: String
    public var line: Int
    public init(level: Level, message: String, source: String, line: Int) {
        self.level = level
        self.message = message
        self.source = source
        self.line = line
    }
}

/// What the page reports through the Media Session API while media plays.
public struct MediaSessionInfo: Sendable, Equatable {
    public var title: String
    public var artist: String
    public var album: String
    public var artworkURL: URL?
    public var isPlaying: Bool
    public init(title: String, artist: String, album: String, artworkURL: URL?, isPlaying: Bool) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.isPlaying = isPlaying
    }
}
