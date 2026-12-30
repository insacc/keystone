import AppKit
import QuartzCore

/// Covers the site icon and title Chromium draws at the top-left of the floating video window
/// while its controls are up. CEF has no setting for them, so a borderless child panel sits over
/// that strip throughout Chromium's control fades. The buttons on the right stay visible.
///
/// The geometry and timing are Chromium's (`video_overlay_window_views.cc`,
/// `overlay_controls_fade_animation.cc`); recheck them whenever `cef.version` changes.
@MainActor
final class PictureInPictureTitleMask: NSResponder {
    private static let topRowHeight: CGFloat = 34       // kTopControlsHeight
    private static let buttonsWidth: CGFloat = 80       // kOriginRightMargin
    private static let edgeFade: CGFloat = 16           // soft bottom and inner edges
    static let fadeDuration: TimeInterval = 0.25
    private static let autoHideDelay: Duration = .milliseconds(2500)

    private weak var pipWindow: NSWindow?
    private(set) var panel: NSPanel?
    private var fadeOutTask: Task<Void, Never>?
    private var trackingArea: NSTrackingArea?
    private var hideTask: Task<Void, Never>?
    private var observers: [any NSObjectProtocol] = []
    private var clickMonitor: Any?
    private(set) var isMaskVisible = false
    /// Tracks the controls immediately, before the band's delayed fade-out.
    var onVisibilityChange: (Bool) -> Void = { _ in }
    /// Fades the band out towards its inner edge (the right one, or the left one in RTL).
    private let horizontalMask = CAGradientLayer()
    /// Fades the band out below the top row.
    private let verticalMask = CAGradientLayer()

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let frameNotifications = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
        ]
        observers = frameNotifications.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let window = notification.object as? NSWindow else { return }
                MainActor.assumeIsolated { self?.windowChanged(window) }
            }
        }
        let closing = NSWindow.willCloseNotification
        observers.append(center.addObserver(forName: closing, object: nil, queue: .main) { [weak self] notification in
            guard let window = notification.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                guard let self, window === self.pipWindow else { return }
                self.detach()
            }
        })
    }

    private func windowChanged(_ window: NSWindow) {
        guard PictureInPictureCorners.isPictureInPicture(window) else { return }
        if window.isVisible {
            attach(to: window)
        } else if window === pipWindow {
            detach()
        }
    }

    // MARK: - Attaching

    func attach(to window: NSWindow) {
        if pipWindow === window, panel != nil {
            layout()
            return
        }
        detach()
        pipWindow = window

        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = makeContentView()
        self.panel = panel
        isMaskVisible = false
        window.addChildWindow(panel, ordered: .above)

        if let contentView = window.contentView {
            let area = NSTrackingArea(rect: .zero,
                                      options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            contentView.addTrackingArea(area)
            trackingArea = area
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .scrollWheel]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window === self.pipWindow else { return }
                self.controlsShown()
            }
            return event
        }
        layout()
    }

    func detach() {
        fadeOutTask?.cancel()
        fadeOutTask = nil
        hideTask?.cancel()
        hideTask = nil
        if let trackingArea {
            pipWindow?.contentView?.removeTrackingArea(trackingArea)
        }
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
        }
        if let panel {
            pipWindow?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
        trackingArea = nil
        clickMonitor = nil
        pipWindow = nil
        isMaskVisible = false
    }

    /// Two nested views so the masks multiply: the outer one fades horizontally, the inner
    /// (the black band itself) fades vertically.
    private func makeContentView() -> NSView {
        let outer = NSView()
        outer.wantsLayer = true
        outer.layer?.backgroundColor = NSColor.clear.cgColor
        outer.layer?.mask = horizontalMask

        let inner = NSView()
        inner.wantsLayer = true
        inner.autoresizingMask = [.width, .height]
        inner.layer?.backgroundColor = NSColor.black.cgColor
        inner.layer?.mask = verticalMask
        outer.addSubview(inner)

        for mask in [horizontalMask, verticalMask] {
            mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        }
        return outer
    }

    private func layout() {
        guard let window = pipWindow, let panel else { return }
        let titleWidth = window.frame.width - Self.buttonsWidth
        guard titleWidth > 0 else {
            panel.orderOut(nil)
            return
        }
        let width = titleWidth + Self.edgeFade
        let height = Self.topRowHeight + Self.edgeFade
        // Chromium mirrors the top row in right-to-left locales.
        let isRightToLeft = NSApp.userInterfaceLayoutDirection == .rightToLeft
        let frame = NSRect(
            x: isRightToLeft ? window.frame.maxX - width : window.frame.minX,
            y: window.frame.maxY - height,
            width: width,
            height: height
        )
        if !panel.isVisible {
            window.addChildWindow(panel, ordered: .above)
        }
        panel.setFrame(frame, display: true)

        let bounds = NSRect(origin: .zero, size: frame.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.contentView?.frame = bounds
        panel.contentView?.subviews.first?.frame = bounds
        horizontalMask.frame = bounds
        // Unit space, y up: x = 0 is the leading edge in left-to-right.
        let opaqueWidth = NSNumber(value: Double(titleWidth / width))
        horizontalMask.locations = [0, opaqueWidth, 1]
        horizontalMask.startPoint = CGPoint(x: isRightToLeft ? 1 : 0, y: 0.5)
        horizontalMask.endPoint = CGPoint(x: isRightToLeft ? 0 : 1, y: 0.5)
        verticalMask.frame = bounds
        verticalMask.locations = [0, NSNumber(value: Double(Self.topRowHeight / height)), 1]
        verticalMask.startPoint = CGPoint(x: 0.5, y: 1)
        verticalMask.endPoint = CGPoint(x: 0.5, y: 0)
        CATransaction.commit()
    }

    // MARK: - Following Chromium's controls

    override func mouseEntered(with event: NSEvent) {
        controlsShown()
    }

    override func mouseMoved(with event: NSEvent) {
        controlsShown()
    }

    override func mouseExited(with event: NSEvent) {
        // Moving onto the video title is not leaving the window; keep the band behind it.
        if pointerIsOverSiblingPanel() {
            controlsShown()
            return
        }
        hideTask?.cancel()
        hideTask = nil
        setMaskVisible(false)
    }

    /// Chromium shows its controls on any mouse event and hides them after a quiet period.
    private func controlsShown() {
        setMaskVisible(true)
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.autoHideDelay)
            guard let self, !Task.isCancelled else { return }
            // The pointer resting on the title sends no events; keep the band up while it is there.
            if self.pointerIsOverSiblingPanel() {
                self.controlsShown()
            } else {
                self.setMaskVisible(false)
            }
        }
    }

    /// True when the pointer is over another shown, clickable panel attached to the floating window
    /// (the video title). Hidden or click-through panels don't count.
    func pointerIsOverSiblingPanel(at mouse: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard let pipWindow else { return false }
        return pipWindow.childWindows?.contains { child in
            child !== panel && child.isVisible && !child.ignoresMouseEvents && child.frame.contains(mouse)
        } ?? false
    }

    /// Stay opaque throughout Chromium's fades so its title never shows through Keystone's.
    private func setMaskVisible(_ visible: Bool) {
        guard panel != nil, visible != isMaskVisible else { return }
        isMaskVisible = visible
        fadeOutTask?.cancel()
        fadeOutTask = nil
        if visible {
            setBandAlpha(1, duration: 0)
        } else {
            fadeOutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.fadeDuration))
                guard let self, !Task.isCancelled else { return }
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                self.setBandAlpha(0, duration: reduceMotion ? 0 : Self.fadeDuration)
            }
        }
        onVisibilityChange(visible)
    }

    /// Use the animator even when instant, so it replaces a fade still running.
    private func setBandAlpha(_ alpha: CGFloat, duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            panel?.animator().alphaValue = alpha
        }
    }
}
