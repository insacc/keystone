import AppKit
import AppShell
import EngineKit
import Observation

@MainActor
final class ExtensionPopupController {
    private weak var shell: Shell?
    private let overlayID = "protection.extensionPopup"
    private var current: Popup?
    private var dismissedClick: (id: String, number: Int)?
    var browser: (any EngineTab)? { current?.tab }
    var popupSize: CGSize? { current?.size }

    @MainActor
    private final class Popup {
        let action: ExtensionAction
        let tab: any EngineTab
        var observation: Task<Void, Never>?
        var verification: Task<Void, Never>?
        var timeout: Task<Void, Never>?

        func owns(_ url: URL?) -> Bool {
            url?.scheme == "chrome-extension" && url?.host() == action.id && url?.port == nil
        }
        var deactivation: NSObjectProtocol?
        var closing: NSObjectProtocol?
        var resizing: NSObjectProtocol?
        var anchor: OverlayHost.Anchor?
        var escape: Any?
        var size = CGSize(width: 360, height: 480)

        init(action: ExtensionAction, tab: any EngineTab) {
            self.action = action
            self.tab = tab
        }
    }

    private let loadTimeout: Duration

    private let applicationNotifications: NotificationCenter

    init(shell: Shell, loadTimeout: Duration = .seconds(15), applicationNotifications: NotificationCenter = .default) {
        self.applicationNotifications = applicationNotifications
        self.shell = shell
        self.loadTimeout = loadTimeout
    }

    // Consume the dismissal at the opening click, not the later menu selection.
    private func previousAction(for event: NSEvent?) -> String? {
        defer { dismissedClick = nil }
        if let current { return current.action.id }
        guard let event, event.type == .leftMouseDown || event.type == .leftMouseUp,
              dismissedClick?.number == event.eventNumber else { return nil }
        return dismissedClick?.id
    }

    func overflowSelection(for event: NSEvent?) -> @MainActor (ExtensionAction) -> Void {
        let previous = previousAction(for: event)
        dismiss()
        return { [weak self] action in
            guard action.id != previous else { return }
            self?.activate(action)
        }
    }

    func activate(_ action: ExtensionAction) {
        let previous = previousAction(for: NSApp?.currentEvent)
        dismiss()
        guard previous != action.id, let shell else { return }
        switch action.popup {
        case .none:
            // REQUEST: docs/requests/14-protection.md — native action dispatch in the active tab.
            explain(action, "This action needs Chrome’s toolbar integration. Keystone can only open declared popups.")
        case .unavailable:
            explain(action, "This extension’s popup file is missing or unavailable.")
        case .page(let url):
            guard let space = shell.tabManager.activeSpaceID,
                  let tab = shell.tabManager.makeDetachedTab(url: url, in: space) else {
                explain(action, "The popup couldn’t open in the current profile.")
                return
            }
            let popup = Popup(action: action, tab: tab)
            current = popup
            present(popup)
            observe(popup, shell: shell)
        }
    }

    func dismiss() {
        guard let current else { return }
        finish(current)
    }

    private func finish(_ popup: Popup, closed: Bool = false) {
        guard current === popup else { return }
        current = nil
        popup.observation?.cancel()
        popup.verification?.cancel()
        popup.timeout?.cancel()
        if let deactivation = popup.deactivation { applicationNotifications.removeObserver(deactivation) }
        if let closing = popup.closing { NotificationCenter.default.removeObserver(closing) }
        if let resizing = popup.resizing { NotificationCenter.default.removeObserver(resizing) }
        if let escape = popup.escape { NSEvent.removeMonitor(escape) }
        shell?.overlays.hide(overlayID)
        if !closed { popup.tab.close() }
    }

    private func present(_ popup: Popup) {
        guard current === popup, let shell, let content = shell.overlays.window?.contentView else { return }
        let bar = shell.addressBar.locationAnchor?()
        // A temporarily revealed sidebar floats over the full-width page. Match
        // AppShell's PageContainerView.inset on both edges of each axis.
        let bounds = bar == nil ? content.bounds.insetBy(dx: 8, dy: 8) : content.bounds
        let top = min(max(0, bar?.maxY ?? 0) + 6, max(0, bounds.height - 100))
        let width = min(popup.size.width, 800, max(1, bounds.width - 12))
        let height = min(popup.size.height, 600, max(1, bounds.height - top - 6))
        let left = min(max(6, bar?.minX ?? 6), bounds.width - width - 6)
        let frame = CGRect(x: left, y: top, width: width, height: height)
        let anchor: OverlayHost.Anchor = bar == nil ? .page(frame) : .window(frame)
        guard popup.anchor != anchor else { return }
        popup.anchor = anchor
        shell.overlays.showView(overlayID, view: popup.tab.view, at: anchor, options: .init()) { [weak self, weak popup] in
            guard let self, let popup, current === popup else { return }
            overlayDismissed(by: NSApp?.currentEvent)
        }
    }

    func overlayDismissed(by event: NSEvent?) {
        guard let current else { return }
        if let event, event.type == .leftMouseDown {
            dismissedClick = (current.action.id, event.eventNumber)
        }
        finish(current)
    }

    private func observe(_ popup: Popup, shell: Shell) {
        withObservationTracking {
            _ = shell.tabManager.activeSpaceID
        } onChange: { [weak self, weak popup] in
            Task { @MainActor in
                if let popup { self?.finish(popup) }
            }
        }
        popup.deactivation = applicationNotifications.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self, weak popup] _ in
            MainActor.assumeIsolated { if let popup { self?.finish(popup) } }
        }
        if let owner = shell.overlays.window {
            popup.closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                                    object: owner, queue: .main) { [weak self, weak popup] _ in
                MainActor.assumeIsolated { if let popup { self?.finish(popup) } }
            }
            popup.resizing = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: owner, queue: .main
            ) { [weak self, weak popup] _ in
                MainActor.assumeIsolated { if let popup { self?.present(popup) } }
            }
            popup.escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                MainActor.assumeIsolated { self?.dismiss() }
                return nil
            }
        }
        observeBrowser(popup)
    }

    private func armTimeout(_ popup: Popup) {
        // Progress updates must not extend the deadline for this load.
        guard popup.timeout == nil else { return }
        popup.timeout = Task { [weak self, weak popup, loadTimeout] in
            try? await Task.sleep(for: loadTimeout)
            guard !Task.isCancelled, let popup else { return }
            self?.failed(popup)
        }
    }

    private func observeBrowser(_ popup: Popup) {
        armTimeout(popup)
        let updates = popup.tab.stateUpdates()
        popup.observation = Task { [weak self, weak popup] in
            for await state in updates {
                guard let self, let popup, current === popup else { return }
                guard !state.isCrashed, popup.owns(state.url) else { return failed(popup) }
                if state.isLoading {
                    popup.verification?.cancel()
                    popup.verification = nil
                    armTimeout(popup)
                } else if popup.verification == nil {
                    // Keep observing navigation and crashes while JavaScript is pending.
                    popup.verification = Task { [weak self, weak popup] in
                        guard !Task.isCancelled, let popup else { return }
                        await self?.verify(popup)
                    }
                }
            }
            if let popup { self?.finish(popup, closed: true) }
        }
    }

    private func verify(_ popup: Popup) async {
        let tab = popup.tab
        guard !tab.state.isLoading, popup.owns(tab.state.url) else { return }
        let script = """
        (() => {
            const result = {origin: location.origin, id: globalThis.chrome?.runtime?.id};
            try {
                const body = document.body;
                result.width = Math.max(body.scrollWidth, body.offsetWidth);
                result.height = Math.max(body.scrollHeight, body.offsetHeight);
            } catch {}
            return result;
        })()
        """
        let result = try? await tab.executeJavaScript(script) as? [String: Any]
        guard !Task.isCancelled, current === popup, !tab.state.isLoading else { return }
        guard popup.owns(tab.state.url), !tab.state.isCrashed,
              result?["origin"] as? String == "chrome-extension://\(popup.action.id)",
              result?["id"] as? String == popup.action.id else { return failed(popup) }
        popup.timeout?.cancel()
        popup.timeout = nil
        if let width = result?["width"] as? Double, let height = result?["height"] as? Double,
           width.isFinite, height.isFinite, width > 0, height > 0 {
            let measured = CGSize(width: width, height: height)
            if measured != popup.size {
                popup.size = measured
                present(popup)
            }
        }
    }

    private func failed(_ popup: Popup) {
        guard current === popup else { return }
        finish(popup)
        explain(popup.action, "Keystone couldn’t load this extension’s popup. It may require unsupported Chrome features.")
    }

    private func explain(_ action: ExtensionAction, _ message: String) {
        guard let window = shell?.overlays.window else { return }
        let alert = NSAlert()
        alert.messageText = action.title
        alert.informativeText = message
        alert.beginSheetModal(for: window)
    }
}
