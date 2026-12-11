import AppKit
import EngineKitCEF

/// Logs every delegate call. Integration tests set the `on…` hooks to script answers.
@MainActor
final class DemoTabDelegate: EngineTabDelegate {
    weak var app: DemoAppDelegate?

    var onNewTab: ((URL, NewTabDisposition) -> Void)?
    var onPopup: ((any EngineTab, PopupRequest) -> Void)?
    var navigationDecider: ((NavigationRequest) -> NavigationDecision)?
    var permissionAnswer: PermissionDecision? = .deny
    var dialogAnswer: ((JavaScriptDialog) -> JavaScriptDialogResult?)?
    var downloadDirectory: URL?
    var onDownload: ((any EngineDownload) -> Void)?
    var onConsole: ((ConsoleMessage) -> Void)?
    var onMedia: ((MediaSessionInfo?) -> Void)?
    var onClose: ((any EngineTab) -> Void)?

    private func name(_ tab: any EngineTab) -> String {
        tab === app?.tab ? "tab" : "popup"
    }

    func tab(_ tab: any EngineTab, wantsNewTab url: URL, disposition: NewTabDisposition, userGesture: Bool) {
        log("\(name(tab)) wantsNewTab \(url) disposition=\(disposition) gesture=\(userGesture)")
        onNewTab?(url, disposition)
    }

    func tab(_ tab: any EngineTab, didOpenPopup popup: any EngineTab, request: PopupRequest) {
        log("\(name(tab)) didOpenPopup \(request.url?.absoluteString ?? "-") frame=\(String(describing: request.requestedFrame))")
        if let popup = popup as? CEFTab { app?.show(popup: popup, request: request) }
        onPopup?(popup, request)
    }

    func tab(_ tab: any EngineTab, shouldNavigate request: NavigationRequest) -> NavigationDecision {
        let decision = navigationDecider?(request) ?? .allow
        log("\(name(tab)) shouldNavigate \(request.url) redirect=\(request.isRedirect) gesture=\(request.userGesture) -> \(decision)")
        return decision
    }

    func tab(_ tab: any EngineTab, contextMenuFor params: ContextMenuParams) -> NSMenu? {
        let link = params.linkURL?.absoluteString ?? "-"
        log("\(name(tab)) contextMenu at=\(params.location) link=\(link) selection=\"\(params.selectionText)\"")
        let menu = NSMenu()
        let enabled: [EditCommand: Bool] = [.cut: params.canCut, .copy: params.canCopy, .paste: params.canPaste]
        let titles: [EditCommand: String] = [.cut: "Cut", .copy: "Copy", .paste: "Paste", .selectAll: "Select All"]
        for command in [EditCommand.cut, .copy, .paste, .selectAll] {
            let item = MenuAction(title: titles[command] ?? "") { tab.perform(command) }
            item.isEnabled = enabled[command] ?? true
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        menu.addItem(.separator())
        menu.addItem(MenuAction(title: "Inspect") { tab.showDevTools() })
        return menu
    }

    func tab(_ tab: any EngineTab, permissionRequest request: PermissionRequest) async -> PermissionDecision? {
        let kinds = request.kinds.map(\.rawValue).sorted()
        log("\(name(tab)) permission \(request.origin) \(kinds) -> \(String(describing: permissionAnswer))")
        return permissionAnswer
    }

    func tab(_ tab: any EngineTab, destinationForDownload download: any EngineDownload) -> URL? {
        let directory = downloadDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("EngineKitDemo")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(download.suggestedFileName)
        log("\(name(tab)) download \(download.url?.absoluteString.prefix(80) ?? "-") -> \(destination.path)")
        return destination
    }

    func tab(_ tab: any EngineTab, downloadDidUpdate download: any EngineDownload) {
        log("\(name(tab)) download #\(download.id) \(download.status) \(download.receivedBytes)/\(download.totalBytes)")
        onDownload?(download)
    }

    func tab(_ tab: any EngineTab, authChallenge challenge: AuthChallenge) async -> Credentials? {
        log("\(name(tab)) auth \(challenge.host):\(challenge.port) realm=\(challenge.realm ?? "-") -> cancel")
        return nil
    }

    func tab(_ tab: any EngineTab, javaScriptDialog dialog: JavaScriptDialog) async -> JavaScriptDialogResult? {
        let answer = dialogAnswer?(dialog)
        log("\(name(tab)) dialog \(dialog.kind) \"\(dialog.message)\" -> \(answer.map { "\($0.accepted)" } ?? "native")")
        return answer
    }

    func tab(_ tab: any EngineTab, fileChooser request: FileChooserRequest) async -> [URL]? {
        log("\(name(tab)) fileChooser \(request.mode) accept=\(request.acceptTypes) -> native")
        return nil
    }

    func tab(_ tab: any EngineTab, fullscreenChanged isFullscreen: Bool) {
        log("\(name(tab)) fullscreen \(isFullscreen)")
    }

    func tab(_ tab: any EngineTab, renderProcessGone reason: RenderProcessGoneReason) {
        log("\(name(tab)) renderProcessGone \(reason)")
    }

    func tab(_ tab: any EngineTab, consoleMessage message: ConsoleMessage) {
        log("\(name(tab)) console[\(message.level)] \(message.message)")
        onConsole?(message)
    }

    func tab(_ tab: any EngineTab, mediaSessionChanged session: MediaSessionInfo?) {
        log("\(name(tab)) media session \(session.map { "\($0.title) playing=\($0.isPlaying)" } ?? "none")")
        onMedia?(session)
    }

    func tabDidClose(_ tab: any EngineTab) {
        log("\(name(tab)) closed")
        app?.popupClosed(tab)
        onClose?(tab)
    }
}

/// NSMenuItem that runs a closure.
@MainActor
final class MenuAction: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}
