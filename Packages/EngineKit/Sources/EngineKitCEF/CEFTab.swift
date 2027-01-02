import AppKit
import CEFBridge
import EngineKit

/// A tab backed by one CEF browser hosted in a `KSBrowserView`.
///
/// The view object lives for the whole tab. `unload()` closes the browser (its
/// renderer goes away) and keeps the view; `restore()` creates a new browser in it.
@MainActor
public final class CEFTab: NSObject, EngineTab {
    public let id: TabID
    public weak var delegate: (any EngineTabDelegate)?
    public var profile: any EngineProfile { cefProfile }
    let cefProfile: CEFProfile
    private(set) var browserView: KSBrowserView!
    public var view: NSView { browserView }

    enum Lifecycle { case live, unloading, unloaded, closing, closed }
    private(set) var lifecycle: Lifecycle = .live

    let broadcaster: StateBroadcaster<TabState>
    private var browserWaiters: [CheckedContinuation<Bool, Never>] = []
    private var registeredBrowserID = 0

    // Injected CSS: text plus the DevTools id of its on-new-document script.
    private var styles: [CSSKey: (css: String, scriptID: String?)] = [:]
    private let mediaToken = "__ks_media_\(UUID().uuidString.prefix(8))__"
    /// Latest media report per frame (keyed by the monitor's frame id); the tab is audible if any frame is.
    var mediaFrames: [String: (audible: Bool, video: Bool)] = [:]
    private(set) var hidden: Bool

    // Find in page.
    private var findContinuation: CheckedContinuation<FindResult, Never>?
    private var lastFind: (text: String, matchCase: Bool)?
    private var latestFind = FindResult(matchCount: 0, activeMatch: 0)

    var downloads: [UInt32: CEFDownload] = [:]
    /// One open-in-app sheet at a time per tab.
    var isAskingToOpenExternalApp = false

    init(profile: CEFProfile, url: URL?, options: TabOptions) {
        id = options.id ?? TabID()
        cefProfile = profile
        hidden = options.startsHidden
        broadcaster = StateBroadcaster(TabState(url: url, zoomFactor: options.zoomFactor))
        super.init()
        browserView = KSBrowserView(profile: profile.ksProfile, url: url?.absoluteString,
                                    hidden: options.startsHidden, delegate: self)
        if url != nil { update { $0.isLoading = true } }
    }

    /// A popup CEF is about to create; the browser arrives via OnAfterCreated.
    init(popupIn profile: CEFProfile, url: URL?, frame: CGRect) {
        id = TabID()
        cefProfile = profile
        hidden = false
        broadcaster = StateBroadcaster(TabState(url: url, isLoading: true))
        super.init()
        browserView = KSBrowserView(popupWith: profile.ksProfile, frame: frame, delegate: self)
    }

    public var state: TabState { broadcaster.value }
    public func stateUpdates() -> AsyncStream<TabState> { broadcaster.stream() }

    func update(_ change: (inout TabState) -> Void) { broadcaster.update(change) }

    /// CEF browser identifier (0 while none exists).
    public var browserID: Int { browserView.browserID }

    // MARK: Navigation

    public func load(_ url: URL) {
        guard lifecycle != .closing, lifecycle != .closed else { return }
        if lifecycle == .unloaded || lifecycle == .unloading {
            update { $0.url = url }
            restore()
            return
        }
        browserView.loadURL(url.absoluteString)
    }

    public func goBack() { browserView.goBack() }
    public func goForward() { browserView.goForward() }

    public func historyURL(_ direction: HistoryDirection) -> URL? {
        browserView.historyURL(atOffset: direction == .back ? -1 : 1).flatMap(URL.init(string:))
    }

    public func backHistory() async -> [NavigationEntry] {
        // Without a browser `devTools` would wait for one that is still being created.
        guard browserView.hasBrowser,
              let history = try? await devTools("Page.getNavigationHistory"),
              let currentIndex = history["currentIndex"] as? Int,
              let entries = history["entries"] as? [[String: Any]],
              entries.indices.contains(currentIndex) else { return [] }
        return entries[..<currentIndex].reversed().compactMap { entry in
            guard let id = entry["id"] as? Int,
                  let address = entry["url"] as? String, let url = URL(string: address) else { return nil }
            return NavigationEntry(id: id, url: url, title: entry["title"] as? String ?? "")
        }
    }

    public func goBack(to entry: NavigationEntry) {
        guard browserView.hasBrowser else { return }
        if state.isCrashed { update { $0.isCrashed = false } }
        Task { _ = try? await devTools("Page.navigateToHistoryEntry", ["entryId": entry.id]) }
    }

    public func reload(ignoringCache: Bool) {
        if state.isCrashed { update { $0.isCrashed = false } }
        browserView.reloadIgnoringCache(ignoringCache)
    }

    public func stop() { browserView.stopLoad() }

    // MARK: Find

    public func find(_ text: String, forward: Bool, matchCase: Bool) async -> FindResult {
        guard !text.isEmpty, browserView.hasBrowser else {
            stopFind(clearSelection: true)
            return FindResult(matchCount: 0, activeMatch: 0)
        }
        let findNext = lastFind?.text == text && lastFind?.matchCase == matchCase
        lastFind = (text, matchCase)
        finishFind()
        return await withCheckedContinuation { continuation in
            findContinuation = continuation
            browserView.findText(text, forward: forward, matchCase: matchCase, findNext: findNext)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.finishFind()
            }
        }
    }

    private func finishFind() {
        findContinuation?.resume(returning: latestFind)
        findContinuation = nil
    }

    public func stopFind(clearSelection: Bool) {
        lastFind = nil
        latestFind = FindResult(matchCount: 0, activeMatch: 0)
        finishFind()
        browserView.stopFindingAndClearSelection(clearSelection)
    }

    func findResult(count: Int, active: Int, final: Bool) {
        latestFind = FindResult(matchCount: count, activeMatch: active)
        if final { finishFind() }
    }

    // MARK: Page actions

    public func setZoom(_ factor: Double) {
        let clamped = min(max(factor, 0.25), 5)
        update { $0.zoomFactor = clamped }
        browserView.setZoomLevel(Self.zoomLevel(for: clamped))
    }

    /// CEF zoom levels are steps of ×1.2 from 0 (= 100%).
    nonisolated static func zoomLevel(for factor: Double) -> Double { log(factor) / log(1.2) }

    public func executeJavaScript(_ script: String, userGesture: Bool) async throws -> Any? {
        let result = try await devTools("Runtime.evaluate", [
            "expression": script,
            "returnByValue": true,
            "awaitPromise": true,
            "userGesture": userGesture,
        ])
        if let exception = result["exceptionDetails"] as? [String: Any] {
            let description = (exception["exception"] as? [String: Any])?["description"] as? String
            throw EngineError.javaScript(description ?? exception["text"] as? String ?? "exception")
        }
        guard let remote = result["result"] as? [String: Any] else { return nil }
        if remote["type"] as? String == "undefined" { return nil }
        return remote["value"]
    }

    public func insertCSS(_ css: String) async throws -> CSSKey {
        let key = CSSKey("ks-css-\(UUID().uuidString)")
        let source = PageScripts.insertStyle(id: key.rawValue, css: css)
        let added = try await devTools("Page.addScriptToEvaluateOnNewDocument", ["source": source])
        styles[key] = (css, added["identifier"] as? String)
        _ = try await executeJavaScript(source)
        return key
    }

    public func removeCSS(_ key: CSSKey) async {
        guard let entry = styles.removeValue(forKey: key) else { return }
        if let scriptID = entry.scriptID {
            _ = try? await devTools("Page.removeScriptToEvaluateOnNewDocument", ["identifier": scriptID])
        }
        _ = try? await executeJavaScript(PageScripts.removeStyle(id: key.rawValue))
    }

    public func takeSnapshot(rect: CGRect?) async -> NSImage? {
        var params: [String: Any] = ["format": "png"]
        let zoom = state.zoomFactor
        if let rect {
            params["clip"] = [
                "x": rect.minX / zoom, "y": rect.minY / zoom,
                "width": rect.width / zoom, "height": rect.height / zoom, "scale": 1,
            ]
        }
        guard let result = try? await devTools("Page.captureScreenshot", params),
              let base64 = result["data"] as? String,
              let data = Data(base64Encoded: base64),
              let image = NSImage(data: data) else { return nil }
        image.size = rect?.size ?? browserView.pageSize
        return image
    }

    public func showDevTools() { browserView.showDevTools() }
    public func toggleDevTools() { browserView.toggleDevTools() }
    public func print() { browserView.printPage() }

    public func perform(_ command: EditCommand) {
        let index: Int
        switch command {
        case .undo: index = 0
        case .redo: index = 1
        case .cut: index = 2
        case .copy: index = 3
        case .paste: index = 4
        case .pasteAndMatchStyle: index = 5
        case .delete: index = 6
        case .selectAll: index = 7
        }
        browserView.performEditCommand(index)
    }

    public func setMuted(_ muted: Bool) {
        update { $0.isMuted = muted }
        browserView.setAudioMuted(muted)
    }

    public func requestPictureInPicture() async throws {
        _ = try await executeJavaScript(PageScripts.togglePictureInPicture, userGesture: true)
    }

    public func setHidden(_ hidden: Bool) {
        self.hidden = hidden
        browserView.setBrowserHidden(hidden)
    }

    // MARK: Memory

    public func unload() {
        guard lifecycle == .live else { return }
        lifecycle = .unloading
        finishFind()
        mediaFrames.removeAll()
        update {
            $0.isUnloaded = true
            $0.isLoading = false
            $0.isAudible = false
            $0.hasVideoPlaying = false
        }
        browserView.unloadBrowser()
    }

    public func restore() {
        guard lifecycle == .unloaded || lifecycle == .unloading else { return }
        lifecycle = .live
        update {
            $0.isUnloaded = false
            $0.isCrashed = false
            $0.isLoading = true
        }
        browserView.restoreBrowser(withURL: state.url?.absoluteString ?? "about:blank")
    }

    public func close() {
        guard lifecycle != .closing, lifecycle != .closed else { return }
        lifecycle = .closing
        browserView.closeBrowser()
    }
}

extension CEFTab {
    // MARK: DevTools protocol

    /// Waits until a browser exists (creation is asynchronous). False if the tab is unloaded or closed.
    private func awaitBrowser() async -> Bool {
        if browserView.hasBrowser { return true }
        guard lifecycle == .live else { return false }
        return await withCheckedContinuation { browserWaiters.append($0) }
    }

    private func resumeBrowserWaiters(_ available: Bool) {
        let waiters = browserWaiters
        browserWaiters.removeAll()
        for waiter in waiters { waiter.resume(returning: available) }
    }

    /// Sends a DevTools protocol command to this tab and returns its result object.
    func devTools(_ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        guard await awaitBrowser() else { throw EngineError.tabClosed }
        let json = try params.flatMap { String(bytes: try JSONSerialization.data(withJSONObject: $0), encoding: .utf8) }
        let (success, data): (Bool, Data) = await withCheckedContinuation { done in
            browserView.executeDevToolsMethod(method, paramsJSON: json) { done.resume(returning: ($0, $1)) }
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard success else {
            throw EngineError.devTools("\(method): \(object["message"] as? String ?? "failed")")
        }
        return object
    }

    func clearSiteStorageForCurrentOrigin() async {
        guard let url = state.url, let scheme = url.scheme, let host = url.host() else { return }
        let origin = url.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
        _ = try? await devTools("Storage.clearDataForOrigin", [
            "origin": origin,
            "storageTypes": "local_storage,indexeddb,cache_storage,service_workers,file_systems,websql,shared_storage",
        ])
    }

    // MARK: Browser lifecycle (from the bridge delegate)

    func browserCreated() {
        registeredBrowserID = browserView.browserID
        cefProfile.engine.tabRegistry.set(id, forBrowser: registeredBrowserID)
        if state.isMuted { browserView.setAudioMuted(true) }
        if state.zoomFactor != 1 { browserView.setZoomLevel(Self.zoomLevel(for: state.zoomFactor)) }
        if hidden { browserView.setBrowserHidden(true) }
        resumeBrowserWaiters(true)
        Task { await installPageScripts() }
    }

    /// Re-registers on-new-document scripts in a fresh browser (first creation and restore).
    private func installPageScripts() async {
        // On-new-document scripts only run while the Page domain is enabled.
        _ = try? await devTools("Page.enable")
        _ = try? await devTools("Page.addScriptToEvaluateOnNewDocument",
                                ["source": PageScripts.mediaMonitor(token: mediaToken)])
        for (key, entry) in styles {
            let source = PageScripts.insertStyle(id: key.rawValue, css: entry.css)
            let added = try? await devTools("Page.addScriptToEvaluateOnNewDocument", ["source": source])
            styles[key]?.scriptID = added?["identifier"] as? String
            _ = try? await executeJavaScript(source)
        }
    }

    func pageLoaded() {
        // The first document may have committed before the media script was registered.
        Task { _ = try? await executeJavaScript(PageScripts.mediaMonitor(token: mediaToken)) }
    }

    func browserClosed() {
        cefProfile.engine.tabRegistry.set(nil, forBrowser: registeredBrowserID)
        registeredBrowserID = 0
        finishFind()
        switch lifecycle {
        case .unloading:
            lifecycle = .unloaded
            resumeBrowserWaiters(false)
        case .unloaded:
            resumeBrowserWaiters(false)
        case .live, .closing, .closed:
            // Closed for good: by close(), by the page (window.close) or at quit.
            guard lifecycle != .closed else { return }
            lifecycle = .closed
            resumeBrowserWaiters(false)
            broadcaster.finish()
            cefProfile.remove(self)
            delegate?.tabDidClose(self)
        }
    }

    /// Handles a console message; true if it was an internal media report.
    func handleInternalConsole(_ message: String) -> Bool {
        guard message.hasPrefix(mediaToken) else { return false }
        let json = Data(message.dropFirst(mediaToken.count).utf8)
        guard let report = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return true }
        if report["pictureInPictureLeft"] as? Bool == true {
            // The page cannot tell why it ended; only a click on "Back to tab" brings the tab forward.
            if KSEngine.consumePictureInPictureBackToTabClick() { delegate?.tabDidRequestActivation(self) }
            return true
        }
        let frame = report["frame"] as? String ?? ""
        let isTop = report["top"] as? Bool ?? true
        mediaFrames[frame] = (report["audible"] as? Bool ?? false, report["video"] as? Bool ?? false)
        let audible = mediaFrames.values.contains { $0.audible }
        let video = mediaFrames.values.contains { $0.video }
        update { ($0.isAudible, $0.hasVideoPlaying) = (audible, video) }
        guard isTop else { return true }
        var session: MediaSessionInfo?
        if let info = report["session"] as? [String: Any] {
            let artwork = (info["artwork"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
            session = MediaSessionInfo(title: info["title"] as? String ?? "", artist: info["artist"] as? String ?? "",
                                       album: info["album"] as? String ?? "", artworkURL: artwork,
                                       isPlaying: report["playing"] as? Bool ?? false)
        }
        delegate?.tab(self, mediaSessionChanged: session)
        return true
    }
}
