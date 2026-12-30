import AppKit
import CEFBridge
import EngineKit

// Translates bridge callbacks into TabState updates and EngineTabDelegate calls.
extension CEFTab: KSBrowserViewDelegate {
    public func browserViewDidCreateBrowser(_ view: KSBrowserView) { browserCreated() }
    public func browserViewDidClose(_ view: KSBrowserView) { browserClosed() }

    public func browserView(_ view: KSBrowserView, addressChanged url: String, canGoBack back: Bool,
                            canGoForward forward: Bool) {
        update {
            if let url = URL(string: url) { Self.movePage(&$0, to: url) }
            $0.canGoBack = back
            $0.canGoForward = forward
        }
    }

    /// Records the page's address. On another host the old icon is dropped at once, in
    /// favour of the site's default one until the page reports its own.
    private static func movePage(_ state: inout TabState, to url: URL) {
        if state.url?.host() != url.host() {
            state.faviconURL = defaultIconURL(for: url)
            state.faviconData = nil
        }
        state.url = url
    }

    /// `/favicon.ico` on the page's site; nil for anything but a web page.
    private static func defaultIconURL(for page: URL) -> URL? {
        guard ["http", "https"].contains(page.scheme ?? ""), page.host() != nil else { return nil }
        return URL(string: "/favicon.ico", relativeTo: page)?.absoluteURL
    }

    public func browserView(_ view: KSBrowserView, titleChanged title: String) {
        update { $0.title = title }
    }

    public func browserView(_ view: KSBrowserView, faviconURLsChanged urls: [String]) {
        guard let first = urls.first, let url = URL(string: first) else {
            update {
                $0.faviconURL = nil
                $0.faviconData = nil
            }
            return
        }
        guard url != state.faviconURL || state.faviconData == nil else { return }
        update { $0.faviconURL = url }
        view.downloadImage(first) { [weak self] png in
            guard let self, self.state.faviconURL == url else { return }
            self.update { $0.faviconData = png }
        }
    }

    public func browserView(_ view: KSBrowserView, loadingChanged isLoading: Bool, canGoBack back: Bool,
                            canGoForward forward: Bool) {
        update {
            $0.isLoading = isLoading
            $0.canGoBack = back
            $0.canGoForward = forward
            if !isLoading { $0.progress = 1 }
        }
    }

    public func browserView(_ view: KSBrowserView, progressChanged progress: Double) {
        update { $0.progress = progress }
    }

    public func browserView(_ view: KSBrowserView, loadStartedInMainFrame url: String) {
        // Every frame's media report belongs to the old page.
        mediaFrames.removeAll()
        update {
            $0.isAudible = false
            $0.hasVideoPlaying = false
        }
    }

    public func browserView(_ view: KSBrowserView, loadEndedWithStatus status: Int) { pageLoaded() }

    /// Chromium's `net::ERR_ABORTED`: the load was cancelled, so the old page is still on screen.
    private static let loadAbortedCode = -3

    /// CEF reports no address change or load start for a page that fails to load, so the
    /// error page's address comes from here.
    public func browserView(_ view: KSBrowserView, loadFailedWithCode code: Int, text: String, url: String) {
        if code != Self.loadAbortedCode, let failedURL = URL(string: url) {
            update { Self.movePage(&$0, to: failedURL) }
        }
        delegate?.tab(self, consoleMessage: ConsoleMessage(level: .error, message: "Load failed (\(code)) \(text)",
                                                           source: url, line: 0))
    }

    public func browserView(_ view: KSBrowserView, fullscreenChanged fullscreen: Bool) {
        update { $0.isFullscreen = fullscreen }
        delegate?.tab(self, fullscreenChanged: fullscreen)
    }

    public func browserView(_ view: KSBrowserView, consoleMessage message: String, level: Int, source: String,
                            line: Int) {
        if handleInternalConsole(message) { return }
        let mapped: ConsoleMessage.Level = switch level {
        case 3: .error
        case 2: .warning
        case 1: .info
        default: .verbose
        }
        delegate?.tab(self, consoleMessage: ConsoleMessage(level: mapped, message: message, source: source, line: line))
    }

    public func browserView(_ view: KSBrowserView, wantsNewTab url: String, disposition: KSDisposition,
                            userGesture: Bool) {
        guard let url = URL(string: url) else { return }
        let mapped: NewTabDisposition = switch disposition {
        case .backgroundTab: .background
        case .newWindow: .newWindow
        default: .foreground
        }
        delegate?.tab(self, wantsNewTab: url, disposition: mapped, userGesture: userGesture)
    }

    public func browserView(_ view: KSBrowserView, popupViewForURL url: String, userGesture: Bool,
                            frame: NSRect) -> KSBrowserView? {
        guard let delegate else { return nil }
        let popup = CEFTab(popupIn: cefProfile, url: URL(string: url), frame: frame)
        cefProfile.adopt(popup)
        let requested = frame.width > 0 && frame.height > 0 ? frame : nil
        delegate.tab(self, didOpenPopup: popup, request: PopupRequest(url: URL(string: url), userGesture: userGesture,
                                                                      requestedFrame: requested))
        return popup.browserView
    }

    public func browserView(_ view: KSBrowserView, shouldNavigateTo url: String, userGesture: Bool,
                            isRedirect: Bool) -> KSNavigationVerdict {
        guard let target = URL(string: url) else { return .allow }
        // Loading it would replace the page with ERR_UNKNOWN_URL_SCHEME; cancelling keeps the
        // page and its address while the open-in-app sheet asks.
        if ExternalApps.isExternal(target) {
            browserView(view, wantsExternalURL: url)
            return .cancel
        }
        guard let delegate else { return .allow }
        switch delegate.tab(self, shouldNavigate: NavigationRequest(url: target, isRedirect: isRedirect,
                                                                   userGesture: userGesture)) {
        case .allow:
            return .allow
        case .cancel:
            return .cancel
        case .openInNewTab(let disposition):
            delegate.tab(self, wantsNewTab: target, disposition: disposition, userGesture: userGesture)
            return .cancel
        }
    }

    public func browserView(_ view: KSBrowserView, wantsExternalURL url: String) {
        guard let target = URL(string: url), let scheme = target.scheme?.lowercased() else { return }
        // Pages probe for apps with private schemes (TikTok tries bytedance:), often without a
        // click. Like Chrome, only log it: an alert would blame the user for the page's guess.
        guard let appName = ExternalApps.appName(for: target) else {
            delegate?.tab(self, consoleMessage: ConsoleMessage(
                level: .warning, message: "Did not open \(scheme): link: no app on this Mac opens it",
                source: url, line: 0))
            return
        }
        guard !isAskingToOpenExternalApp else { return }
        guard let window = view.window, window.isVisible else {
            delegate?.tab(self, consoleMessage: ConsoleMessage(
                level: .warning, message: "Did not open \(target.scheme ?? "")-link: the tab is not on screen",
                source: url, line: 0))
            return
        }
        isAskingToOpenExternalApp = true
        Task {
            await ExternalApps.open(target, with: appName, requestedBy: state.url?.host(), in: window)
            isAskingToOpenExternalApp = false
        }
    }

    public func browserView(_ view: KSBrowserView, showContextMenu info: KSContextMenuInfo) -> Bool {
        let params = ContextMenuParams(
            location: info.location,
            pageURL: URL(string: info.pageURL),
            frameURL: URL(string: info.frameURL),
            linkURL: info.linkURL.isEmpty ? nil : URL(string: info.linkURL),
            linkText: info.linkText.isEmpty ? nil : info.linkText,
            mediaKind: ContextMenuParams.MediaKind(cefMediaType: info.mediaType),
            mediaURL: info.sourceURL.isEmpty ? nil : URL(string: info.sourceURL),
            selectionText: info.selectionText,
            isEditable: info.editable,
            canCopy: info.canCopy,
            canPaste: info.canPaste,
            canCut: info.canCut,
            misspelledWord: info.misspelledWord.isEmpty ? nil : info.misspelledWord,
            spellingSuggestions: info.suggestions
        )
        guard let menu = delegate?.tab(self, contextMenuFor: params) else { return true }
        // Pop up after CEF's callback returns, so its tracking loop is not nested in CEF.
        DispatchQueue.main.async { [weak view] in
            guard let view else { return }
            let point = NSPoint(x: info.location.x, y: view.isFlipped ? info.location.y : view.bounds.height - info.location.y)
            menu.popUp(positioning: nil, at: point, in: view)
        }
        return true
    }

    public func browserView(_ view: KSBrowserView, permissionRequestFromOrigin origin: String, mask: UInt64,
                            completion: @escaping (Bool) -> Void) {
        let kinds = PermissionKind.kinds(fromMask: mask)
        let store = cefProfile.permissions
        let stored = kinds.map { store.decision(for: origin, kind: $0) }
        if !kinds.isEmpty, stored.allSatisfy({ $0 == .allow }) { return completion(true) }
        if stored.contains(.deny) { return completion(false) }
        guard let delegate else { return completion(false) }
        let request = PermissionRequest(origin: origin, kinds: kinds)
        Task {
            let decision = await delegate.tab(self, permissionRequest: request)
            completion(decision == .allow)
        }
    }

    public func browserView(_ view: KSBrowserView, destinationForDownload info: KSDownloadInfo) -> String? {
        let download = CEFDownload(info: info, tab: self)
        downloads[info.identifier] = download
        let chosen = delegate.map { $0.tab(self, destinationForDownload: download) }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
                .appendingPathComponent(info.suggestedFileName)
        guard let chosen else {
            download.markCanceled()
            delegate?.tab(self, downloadDidUpdate: download)
            downloads[info.identifier] = nil
            return nil
        }
        let destination = CEFDownload.uniqueDestination(for: chosen)
        download.destination = destination
        return destination.path
    }

    public func browserView(_ view: KSBrowserView, downloadUpdated info: KSDownloadInfo) {
        guard let download = downloads[info.identifier] else { return }
        download.apply(info)
        delegate?.tab(self, downloadDidUpdate: download)
        if download.status == .complete || download.status == .canceled { downloads[info.identifier] = nil }
    }

    // Signature fixed by the Objective-C protocol (CEFBridge.h).
    // swiftlint:disable:next function_parameter_count
    public func browserView(_ view: KSBrowserView, authChallengeForHost host: String, port: Int, realm: String,
                            scheme: String, isProxy: Bool,
                            completion: @escaping (String?, String?) -> Void) {
        guard let delegate else { return completion(nil, nil) }
        let challenge = AuthChallenge(host: host, port: port, realm: realm.isEmpty ? nil : realm, scheme: scheme,
                                      isProxy: isProxy)
        Task {
            let credentials = await delegate.tab(self, authChallenge: challenge)
            completion(credentials?.user, credentials?.password)
        }
    }

    // swiftlint:disable:next function_parameter_count
    public func browserView(_ view: KSBrowserView, javaScriptDialog kind: Int, origin: String, message: String,
                            defaultText: String, isReload: Bool,
                            completion: @escaping (Bool, String?) -> Void) -> Bool {
        let mapped: JavaScriptDialog.Kind = switch kind {
        case 0: .alert
        case 1: .confirm
        case 2: .prompt
        default: .beforeUnload
        }
        let dialog = JavaScriptDialog(kind: mapped, origin: origin, message: message, defaultPromptText: defaultText,
                                      isReload: isReload)
        Task {
            let answer = await delegate?.tab(self, javaScriptDialog: dialog)
            let result = if let answer { answer } else { await DefaultPanels.run(dialog, in: view.window) }
            completion(result.accepted, result.promptText)
        }
        return true
    }

    // swiftlint:disable:next function_parameter_count
    public func browserView(_ view: KSBrowserView, fileChooserMode mode: Int, title: String, defaultPath: String,
                            acceptTypes: [String], completion: @escaping ([String]?) -> Void) -> Bool {
        let mapped: FileChooserRequest.Mode = switch mode {
        case 1: .openMultiple
        case 2: .openFolder
        case 3: .save
        default: .open
        }
        let request = FileChooserRequest(mode: mapped, title: title, defaultPath: defaultPath, acceptTypes: acceptTypes)
        Task {
            let answer = await delegate?.tab(self, fileChooser: request)
            let urls = if let answer { answer } else { await DefaultPanels.choose(request, in: view.window) }
            completion(urls.isEmpty ? nil : urls.map(\.path))
        }
        return true
    }

    public func browserView(_ view: KSBrowserView, renderProcessGone status: Int) {
        let reason: RenderProcessGoneReason = switch status {
        case 1: .killed
        case 2: .crashed
        case 3: .outOfMemory
        case 4: .launchFailed
        case 0: .abnormal
        default: .other
        }
        mediaFrames.removeAll()
        update {
            $0.isCrashed = true
            $0.isLoading = false
            $0.isAudible = false
            $0.hasVideoPlaying = false
        }
        delegate?.tab(self, renderProcessGone: reason)
    }

    public func browserView(_ view: KSBrowserView, findResultCount count: Int, activeMatch active: Int,
                            finalUpdate: Bool) {
        findResult(count: count, active: active, final: finalUpdate)
    }
}

extension PermissionKind {
    static func kinds(fromMask mask: UInt64) -> Set<PermissionKind> {
        let table: [(KSPermission, PermissionKind)] = [
            (.camera, .camera), (.microphone, .microphone), (.screenCapture, .screenCapture),
            (.geolocation, .geolocation), (.notifications, .notifications), (.clipboard, .clipboard),
            (.MIDI, .midi), (.storageAccess, .storageAccess), (.windowManagement, .windowManagement),
            (.localFonts, .localFonts), (.idleDetection, .idleDetection), (.protectedMedia, .protectedMedia),
            (.other, .other),
        ]
        let permissions = KSPermission(rawValue: mask)
        return Set(table.filter { permissions.contains($0.0) }.map(\.1))
    }
}

extension ContextMenuParams.MediaKind {
    init(cefMediaType value: Int) {
        self = switch value {
        case 1: .image
        case 2: .video
        case 3: .audio
        case 4: .canvas
        case 5: .file
        case 6: .plugin
        default: .none
        }
    }
}
