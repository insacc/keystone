import AppKit
import DesignSystem
import SwiftUI

/// Shows SwiftUI content in child panels of the browser window: the command bar,
/// Peek, the find bar, popovers. Child windows always sit above web content
/// (a subview over Chromium's view would fight it for z-order and input).
/// With several browser windows it follows the focused one.
@MainActor
public final class OverlayHost {
    /// Where an overlay goes. Rects use top-left-origin coordinates.
    public enum Anchor: Sendable, Equatable {
        /// A rect relative to the window's content area.
        case window(CGRect)
        /// Horizontally centred in the window, `top` points below the top edge.
        case windowCentered(size: CGSize, top: CGFloat)
        /// A rect relative to the web page area.
        case page(CGRect)
        /// Centred in the web page area.
        case pageCentered(size: CGSize)
        /// Top-trailing corner of the page area, inset by `inset`.
        case pageTopTrailing(size: CGSize, inset: CGFloat)
    }

    public struct Options: Sendable {
        /// The panel takes keyboard focus (text fields).
        public var takesFocus: Bool
        /// Clicking elsewhere in the app, or Escape, hides it.
        public var dismissOnOutsideClick: Bool
        public var cornerRadius: CGFloat
        public var hasShadow: Bool

        public init(takesFocus: Bool = true, dismissOnOutsideClick: Bool = true, cornerRadius: CGFloat = CornerRadius.panel,
                    hasShadow: Bool = true) {
            self.takesFocus = takesFocus
            self.dismissOnOutsideClick = dismissOnOutsideClick
            self.cornerRadius = cornerRadius
            self.hasShadow = hasShadow
        }
    }

    private struct Entry {
        let panel: OverlayPanel
        let anchor: Anchor
        let options: Options
        let onDismiss: (() -> Void)?
    }

    public private(set) weak var window: NSWindow?
    /// The page area in window content coordinates (bottom-left origin), from the content view.
    var pageFrameProvider: () -> NSRect = { .zero }
    private var entries: [String: Entry] = [:]
    private var observers: [NSObjectProtocol] = []
    private var clickMonitor: Any?

    public init() {}

    /// Moves to `window`. Overlays open over the previous one are dismissed.
    func attach(to window: NSWindow, pageFrame: @escaping () -> NSRect) {
        guard window !== self.window else {
            pageFrameProvider = pageFrame
            return
        }
        // The previous window must not take focus back from the new one.
        for id in Array(entries.keys) { hide(id, notify: true, returnsFocus: false) }
        let center = NotificationCenter.default
        observers.forEach(center.removeObserver)
        observers = []
        self.window = window
        pageFrameProvider = pageFrame
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.layoutAll() }
            })
        }
    }

    /// Ids of overlays currently shown.
    public var visibleIDs: [String] { Array(entries.keys) }

    public func isShowing(_ id: String) -> Bool { entries[id] != nil }

    /// Shows (or replaces) overlay `id`.
    public func show<Content: View>(_ id: String, at anchor: Anchor, options: Options = Options(),
                                    onDismiss: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        showView(id, view: NSHostingView(rootView: content()), at: anchor, options: options, onDismiss: onDismiss)
    }

    /// Shows (or replaces) overlay `id` with an AppKit view.
    public func showView(_ id: String, view: NSView, at anchor: Anchor, options: Options = Options(),
                         onDismiss: (() -> Void)? = nil) {
        hide(id, notify: false)
        guard let window else { return }
        let panel = OverlayPanel(takesFocus: options.takesFocus)
        view.wantsLayer = true
        view.layer?.applyCornerRadius(options.cornerRadius)
        view.layer?.masksToBounds = true
        panel.contentView = view
        panel.hasShadow = options.hasShadow
        panel.onCancel = { [weak self] in self?.hide(id) }
        entries[id] = Entry(panel: panel, anchor: anchor, options: options, onDismiss: onDismiss)
        layout(panel, anchor: anchor)
        window.addChildWindow(panel, ordered: .above)
        if options.takesFocus { panel.makeKey() }
        updateClickMonitor()
    }

    /// Hides overlay `id`; its `onDismiss` runs.
    public func hide(_ id: String) { hide(id, notify: true) }

    public func hideAll() {
        for id in Array(entries.keys) { hide(id) }
    }

    /// The panel showing overlay `id`.
    public func panel(_ id: String) -> NSPanel? { entries[id]?.panel }

    private func hide(_ id: String, notify: Bool, returnsFocus: Bool = true) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        // Read before ordering out: only the overlay that had focus hands it back.
        let wasKey = entry.panel.isKeyWindow
        window?.removeChildWindow(entry.panel)
        entry.panel.orderOut(nil)
        entry.panel.contentView = nil  // release the view so it can be re-parented
        if notify { entry.onDismiss?() }
        updateClickMonitor()
        if wasKey, returnsFocus { window?.makeKey() }
    }

    /// The screen frame an anchor resolves to (bottom-left origin), for tests and layout.
    func screenFrame(for anchor: Anchor) -> NSRect? {
        guard let window, let content = window.contentView else { return nil }
        let bounds = content.bounds
        let page = pageFrameProvider()
        let local: NSRect
        switch anchor {
        case .window(let rect):
            local = NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        case let .windowCentered(size, top):
            local = NSRect(x: bounds.midX - size.width / 2, y: bounds.height - top - size.height,
                           width: size.width, height: size.height)
        case .page(let rect):
            local = NSRect(x: page.minX + rect.minX, y: page.maxY - rect.maxY, width: rect.width, height: rect.height)
        case .pageCentered(let size):
            local = NSRect(x: page.midX - size.width / 2, y: page.midY - size.height / 2,
                           width: size.width, height: size.height)
        case let .pageTopTrailing(size, inset):
            local = NSRect(x: page.maxX - inset - size.width, y: page.maxY - inset - size.height,
                           width: size.width, height: size.height)
        }
        return window.convertToScreen(content.convert(local, to: nil))
    }

    private func layout(_ panel: NSPanel, anchor: Anchor) {
        guard let frame = screenFrame(for: anchor) else { return }
        panel.setFrame(frame, display: true)
    }

    private func layoutAll() {
        for entry in entries.values { layout(entry.panel, anchor: entry.anchor) }
    }

    private func updateClickMonitor() {
        let wantsMonitor = entries.values.contains { $0.options.dismissOnOutsideClick }
        if wantsMonitor, clickMonitor == nil {
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.dismissIfOutside(event) }
                return event
            }
        } else if !wantsMonitor, let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
            clickMonitor = nil
        }
    }

    private func dismissIfOutside(_ event: NSEvent) {
        for (id, entry) in entries where entry.options.dismissOnOutsideClick && event.window !== entry.panel {
            hide(id)
        }
    }
}

/// Borderless panel that can still take keyboard focus and closes on Escape.
///
/// Not `.nonactivatingPanel`: a non-activating panel becomes key while Keystone is
/// in the background and then receives the keystrokes meant for the app in front.
final class OverlayPanel: NSPanel {
    private let takesFocus: Bool
    var onCancel: (() -> Void)?

    init(takesFocus: Bool) {
        self.takesFocus = takesFocus
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        isFloatingPanel = false
        backgroundColor = .clear
        isOpaque = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { takesFocus }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
