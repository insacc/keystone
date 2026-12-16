import AppKit
import EngineKit

/// The engine delegate of every tab TabManager owns (and of their popups).
@MainActor
final class TabEventHandler: EngineTabDelegate {
    weak var manager: TabManager?

    func tab(_ tab: any EngineTab, wantsNewTab url: URL, disposition: NewTabDisposition, userGesture: Bool) {
        guard let manager else { return }
        Task { await manager.openRequested(url, from: tab, disposition: disposition, userGesture: userGesture) }
    }

    func tab(_ tab: any EngineTab, shouldNavigate request: NavigationRequest) -> NavigationDecision {
        manager?.eventHooks.shouldNavigate?(tab, request) ?? .allow
    }

    func tab(_ tab: any EngineTab, didOpenPopup popup: any EngineTab, request: PopupRequest) {
        popup.delegate = self
        manager?.popupPresenter?(popup, request)
    }

    func tab(_ tab: any EngineTab, contextMenuFor params: ContextMenuParams) -> NSMenu? {
        if let menu = manager?.eventHooks.contextMenu?(tab, params) { return menu }
        // Fallback when no feature builds the menu.
        let menu = NSMenu()
        if let link = params.linkURL {
            menu.addItem(ClosureMenuItem(title: "Open Link in New Tab") { [weak manager] in
                guard let manager else { return }
                Task { await manager.openRequested(link, from: tab, disposition: .background) }
            })
            menu.addItem(ClosureMenuItem(title: "Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.absoluteString, forType: .string)
            })
            menu.addItem(.separator())
        }
        if params.isEditable {
            menu.addItem(ClosureMenuItem(title: "Cut", enabled: params.canCut) { tab.perform(.cut) })
        }
        menu.addItem(ClosureMenuItem(title: "Copy", enabled: params.canCopy) { tab.perform(.copy) })
        if params.isEditable {
            menu.addItem(ClosureMenuItem(title: "Paste", enabled: params.canPaste) { tab.perform(.paste) })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Back", enabled: tab.state.canGoBack) { tab.goBack() })
        menu.addItem(ClosureMenuItem(title: "Reload") { tab.reload() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Inspect Element") { tab.showDevTools() })
        menu.autoenablesItems = false
        return menu
    }

    func tab(_ tab: any EngineTab, permissionRequest request: PermissionRequest) async -> PermissionDecision? {
        if let hook = manager?.eventHooks.permission, let decision = await hook(tab, request) { return decision }
        // Fallback prompt when no feature handles permissions.
        let alert = NSAlert()
        let kinds = request.kinds.map(\.rawValue).sorted().joined(separator: ", ")
        alert.messageText = "\(URL(string: request.origin)?.host() ?? request.origin) wants to use: \(kinds)"
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        let response: NSApplication.ModalResponse
        if let window = tab.view.window {
            response = await alert.beginSheetModal(for: window)
        } else {
            response = alert.runModal()
        }
        return response == .alertFirstButtonReturn ? .allow : .deny
    }

    func tab(_ tab: any EngineTab, destinationForDownload download: any EngineDownload) -> URL? {
        if let hook = manager?.eventHooks.downloadDestination { return hook(tab, download) }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
            .appendingPathComponent(download.suggestedFileName)
    }

    func tab(_ tab: any EngineTab, downloadDidUpdate download: any EngineDownload) {
        manager?.eventHooks.downloadUpdated?(tab, download)
    }

    func tab(_ tab: any EngineTab, fullscreenChanged isFullscreen: Bool) {
        manager?.eventHooks.fullscreenChanged?(tab, isFullscreen)
    }

    func tab(_ tab: any EngineTab, mediaSessionChanged session: MediaSessionInfo?) {
        manager?.eventHooks.mediaSessionChanged?(tab, session)
    }

    func tab(_ tab: any EngineTab, consoleMessage message: ConsoleMessage) {
        manager?.eventHooks.consoleMessage?(tab, message)
    }

    func tabDidRequestActivation(_ tab: any EngineTab) {
        manager?.eventHooks.activationRequested?(tab)
    }

    func tabDidClose(_ tab: any EngineTab) {
        manager?.eventHooks.tabClosed?(tab)
        manager?.tabClosedByEngine(tab)
    }
}

/// NSMenuItem that runs a closure.
@MainActor
public final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    public init(title: String, enabled: Bool = true, keyEquivalent: String = "", handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
        isEnabled = enabled
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}
