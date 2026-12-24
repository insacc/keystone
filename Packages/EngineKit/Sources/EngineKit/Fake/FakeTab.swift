import AppKit

/// A tab of the `FakeEngine`. Navigation completes synchronously by default
/// (`completesLoadsImmediately`); everything else the real engine would report
/// is triggered with the `simulate…` methods.
@MainActor
public final class FakeTab: EngineTab {
    public let id: TabID
    public weak var delegate: (any EngineTabDelegate)?
    public let fakeView: FakeTabView
    public var view: NSView { fakeView }
    public var profile: any EngineProfile { fakeProfile }
    public let fakeProfile: FakeProfile

    /// When false, `load` leaves the tab loading until `finishLoading()`.
    public var completesLoadsImmediately = true
    /// Text that `find` searches. Defaults to the title plus URL.
    public var content: String?
    /// Answers `executeJavaScript`. Default returns nil.
    public var javaScriptHandler: (String) throws -> Any? = { _ in nil }

    public private(set) var executedScripts: [(script: String, userGesture: Bool)] = []
    public private(set) var injectedCSS: [CSSKey: String] = [:]
    public private(set) var isHidden: Bool
    public private(set) var isClosed = false
    public private(set) var performedCommands: [EditCommand] = []
    public private(set) var devToolsShown = 0
    public private(set) var devToolsToggled = 0
    public private(set) var printed = 0

    private let broadcaster: StateBroadcaster<TabState>
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    private var nextCSS = 0

    init(profile: FakeProfile, options: TabOptions) {
        id = options.id ?? TabID()
        fakeProfile = profile
        isHidden = options.startsHidden
        broadcaster = StateBroadcaster(TabState(zoomFactor: options.zoomFactor))
        fakeView = FakeTabView()
        fakeView.render(broadcaster.value)
    }

    public var state: TabState { broadcaster.value }
    public func stateUpdates() -> AsyncStream<TabState> { broadcaster.stream() }

    private func update(_ change: (inout TabState) -> Void) {
        broadcaster.update(change)
        fakeView.render(broadcaster.value)
    }

    // MARK: Navigation

    public func load(_ url: URL) {
        guard !isClosed else { return }
        if let current = state.url, current != url {
            backStack.append(current)
            forwardStack.removeAll()
        }
        navigate(to: url)
    }

    private func navigate(to url: URL) {
        update {
            $0.url = url
            $0.title = url.host() ?? url.absoluteString
            $0.isLoading = true
            $0.progress = 0.1
            $0.isCrashed = false
            $0.isUnloaded = false
            $0.canGoBack = !backStack.isEmpty
            $0.canGoForward = !forwardStack.isEmpty
        }
        if completesLoadsImmediately { finishLoading() }
    }

    public func finishLoading(title: String? = nil) {
        update {
            $0.isLoading = false
            $0.progress = 1
            if let title { $0.title = title }
        }
    }

    public func goBack() {
        guard let previous = backStack.popLast() else { return }
        if let current = state.url { forwardStack.append(current) }
        navigate(to: previous)
    }

    public func goForward() {
        guard let next = forwardStack.popLast() else { return }
        if let current = state.url { backStack.append(current) }
        navigate(to: next)
    }

    public func historyURL(_ direction: HistoryDirection) -> URL? {
        switch direction {
        case .back: backStack.last
        case .forward: forwardStack.last
        }
    }

    /// An entry's `id` is its index in `backStack`.
    public func backHistory() async -> [NavigationEntry] {
        backStack.enumerated().reversed().map { index, url in
            NavigationEntry(id: index, url: url, title: url.host() ?? url.absoluteString)
        }
    }

    public func goBack(to entry: NavigationEntry) {
        guard backStack.indices.contains(entry.id), backStack[entry.id] == entry.url else { return }
        if let current = state.url { forwardStack.append(current) }
        forwardStack.append(contentsOf: backStack[(entry.id + 1)...].reversed())
        backStack.removeSubrange(entry.id...)
        navigate(to: entry.url)
    }

    public func reload(ignoringCache: Bool) {
        if let url = state.url { navigate(to: url) }
    }

    public func stop() { update { $0.isLoading = false } }

    // MARK: Find

    public func find(_ text: String, forward: Bool, matchCase: Bool) async -> FindResult {
        let haystack = content ?? "\(state.title) \(state.url?.absoluteString ?? "")"
        guard !text.isEmpty else { return FindResult(matchCount: 0, activeMatch: 0) }
        let options: String.CompareOptions = matchCase ? [] : [.caseInsensitive]
        var count = 0
        var range = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: text, options: options, range: range) {
            count += 1
            range = found.upperBound..<haystack.endIndex
        }
        return FindResult(matchCount: count, activeMatch: count > 0 ? 1 : 0)
    }

    public func stopFind(clearSelection: Bool) {}

    // MARK: Page actions

    public func setZoom(_ factor: Double) { update { $0.zoomFactor = factor } }

    public func executeJavaScript(_ script: String, userGesture: Bool) async throws -> Any? {
        guard !isClosed else { throw EngineError.tabClosed }
        executedScripts.append((script, userGesture))
        return try javaScriptHandler(script)
    }

    public func insertCSS(_ css: String) async throws -> CSSKey {
        guard !isClosed else { throw EngineError.tabClosed }
        nextCSS += 1
        let key = CSSKey("fake-css-\(nextCSS)")
        injectedCSS[key] = css
        return key
    }

    public func removeCSS(_ key: CSSKey) async { injectedCSS[key] = nil }

    public func takeSnapshot(rect: CGRect?) async -> NSImage? {
        let bounds = rect ?? fakeView.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = fakeView.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        fakeView.cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }

    public func showDevTools() { devToolsShown += 1 }
    public func toggleDevTools() { devToolsToggled += 1 }
    public func print() { printed += 1 }
    public func perform(_ command: EditCommand) { performedCommands.append(command) }
    public func setMuted(_ muted: Bool) { update { $0.isMuted = muted } }

    public func requestPictureInPicture() async throws {
        guard state.hasVideoPlaying else { throw EngineError.javaScript("no video") }
    }

    public func setHidden(_ hidden: Bool) { isHidden = hidden }

    public func unload() {
        guard !state.isUnloaded else { return }
        update {
            $0.isUnloaded = true
            $0.isLoading = false
            $0.isAudible = false
            $0.hasVideoPlaying = false
        }
    }

    public func restore() {
        guard state.isUnloaded, let url = state.url else { return }
        navigate(to: url)
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        fakeProfile.remove(self)
        broadcaster.finish()
        delegate?.tabDidClose(self)
    }

    // MARK: Scripted engine events

    public func simulateNewTab(_ url: URL, disposition: NewTabDisposition = .foreground, userGesture: Bool = true) {
        delegate?.tab(self, wantsNewTab: url, disposition: disposition, userGesture: userGesture)
    }

    /// Creates a popup tab in the same profile and reports it, like window.open with features.
    @discardableResult
    public func simulatePopup(_ url: URL, userGesture: Bool = true, frame: CGRect? = nil) -> FakeTab {
        let popup = fakeProfile.makeFakeTab(url: url)
        delegate?.tab(self, didOpenPopup: popup, request: PopupRequest(url: url, userGesture: userGesture,
                                                                       requestedFrame: frame))
        return popup
    }

    /// A page-initiated navigation: asks the delegate, then acts on its decision.
    @discardableResult
    public func simulateNavigation(to url: URL, userGesture: Bool = true, isRedirect: Bool = false) -> NavigationDecision {
        let decision = delegate?.tab(self, shouldNavigate: NavigationRequest(url: url, isRedirect: isRedirect,
                                                                            userGesture: userGesture)) ?? .allow
        switch decision {
        case .allow: load(url)
        case .cancel: break
        case .openInNewTab(let disposition): simulateNewTab(url, disposition: disposition, userGesture: userGesture)
        }
        return decision
    }

    public func simulateContextMenu(_ params: ContextMenuParams) -> NSMenu? {
        delegate?.tab(self, contextMenuFor: params)
    }

    /// Resolves a permission request exactly like the engine: stored decision first, then the delegate.
    public func simulatePermissionRequest(origin: String, kinds: Set<PermissionKind>) async -> PermissionDecision {
        let store = fakeProfile.permissions
        let stored = kinds.map { store.decision(for: origin, kind: $0) }
        if stored.allSatisfy({ $0 == .allow }) { return .allow }
        if stored.contains(.deny) { return .deny }
        let decision = await delegate?.tab(self, permissionRequest: PermissionRequest(origin: origin, kinds: kinds))
        return decision ?? .deny
    }

    @discardableResult
    public func simulateDownload(url: URL, suggestedFileName: String, totalBytes: Int64 = 1000) -> FakeDownload {
        let download = FakeDownload(id: UInt32.random(in: 1...UInt32.max), url: url,
                                    suggestedFileName: suggestedFileName, totalBytes: totalBytes, tab: self)
        download.destination = delegate?.tab(self, destinationForDownload: download)
        if download.destination == nil { download.status = .canceled }
        delegate?.tab(self, downloadDidUpdate: download)
        return download
    }

    func reportDownload(_ download: FakeDownload) { delegate?.tab(self, downloadDidUpdate: download) }

    public func simulateAuthChallenge(_ challenge: AuthChallenge) async -> Credentials? {
        await delegate?.tab(self, authChallenge: challenge)
    }

    public func simulateDialog(_ dialog: JavaScriptDialog) async -> JavaScriptDialogResult? {
        await delegate?.tab(self, javaScriptDialog: dialog)
    }

    public func simulateFileChooser(_ request: FileChooserRequest) async -> [URL]? {
        await delegate?.tab(self, fileChooser: request)
    }

    public func simulateFullscreen(_ isFullscreen: Bool) {
        update { $0.isFullscreen = isFullscreen }
        delegate?.tab(self, fullscreenChanged: isFullscreen)
    }

    public func simulateCrash(_ reason: RenderProcessGoneReason = .crashed) {
        update {
            $0.isCrashed = true
            $0.isLoading = false
            $0.isAudible = false
        }
        delegate?.tab(self, renderProcessGone: reason)
    }

    public func simulateConsole(_ message: String, level: ConsoleMessage.Level = .info) {
        delegate?.tab(self, consoleMessage: ConsoleMessage(level: level, message: message, source: "", line: 0))
    }

    public func simulateMedia(audible: Bool, videoPlaying: Bool, session: MediaSessionInfo? = nil) {
        update {
            $0.isAudible = audible
            $0.hasVideoPlaying = videoPlaying
        }
        delegate?.tab(self, mediaSessionChanged: session)
    }

    public func simulateFavicon(url: URL, data: Data?) {
        update {
            $0.faviconURL = url
            $0.faviconData = data
        }
    }
}

@MainActor
public final class FakeDownload: EngineDownload {
    public let id: UInt32
    public let url: URL?
    public let suggestedFileName: String
    public var mimeType = "application/octet-stream"
    public internal(set) var destination: URL?
    public private(set) var receivedBytes: Int64 = 0
    public let totalBytes: Int64
    public var bytesPerSecond: Int64 = 0
    public internal(set) var status: DownloadStatus = .inProgress
    private weak var tab: FakeTab?

    init(id: UInt32, url: URL, suggestedFileName: String, totalBytes: Int64, tab: FakeTab) {
        self.id = id
        self.url = url
        self.suggestedFileName = suggestedFileName
        self.totalBytes = totalBytes
        self.tab = tab
    }

    /// Advances the download; completes when `bytes` reaches `totalBytes`.
    public func simulateProgress(_ bytes: Int64) {
        guard status == .inProgress else { return }
        receivedBytes = min(bytes, totalBytes)
        if receivedBytes == totalBytes { status = .complete }
        tab?.reportDownload(self)
    }

    public func cancel() { transition(to: .canceled, from: [.inProgress, .paused]) }
    public func pause() { transition(to: .paused, from: [.inProgress]) }
    public func resume() { transition(to: .inProgress, from: [.paused]) }

    private func transition(to new: DownloadStatus, from allowed: Set<DownloadStatus>) {
        guard allowed.contains(status) else { return }
        status = new
        tab?.reportDownload(self)
    }
}

/// What a fake tab looks like on screen: its title and URL as text.
@MainActor
public final class FakeTabView: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        label.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
        ])
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600)) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The text currently shown (title, URL, status).
    public var displayedText: String { label.stringValue }

    func render(_ state: TabState) {
        var lines = [state.title, state.url?.absoluteString ?? "about:blank"]
        if state.isUnloaded { lines.append("(unloaded)") }
        if state.isCrashed { lines.append("(crashed)") }
        label.stringValue = lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
