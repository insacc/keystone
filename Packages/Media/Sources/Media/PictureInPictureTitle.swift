import AppKit
import AppShell
import BrowserCore
import SwiftUI

/// Shows the video's name over the site name Chromium draws in the floating video window's
/// top-left corner; clicking it goes back to the tab. Chromium owns that window and draws its
/// controls itself, so this is a native child panel placed with Chromium's accessibility frames.
/// Clicking the panel activates Keystone, as a click on Chromium's own window does.
/// If the label or the tab can't be found, nothing is shown and Chromium's own label stays.
@MainActor
final class PictureInPictureTitle {
    private static let tickInterval: TimeInterval = 0.1
    private static let maxElements = 200
    private static let minimumWidth: CGFloat = 40
    /// Room left for Chromium's buttons when none is found to the label's right.
    private static let buttonsFallbackWidth: CGFloat = 84
    private static let buttonGap: CGFloat = 8
    /// Distance from the window's left edge where the panel starts, so it covers Chromium's favicon
    /// even when the favicon is not exposed to accessibility.
    private static let leadingInset: CGFloat = 6
    /// Tall enough to cover Chromium's 16 pt favicon plus the label's row.
    private static let minimumHeight: CGFloat = 24

    let tabs: TabManager
    let center: MediaCenter
    let pip: AutoPictureInPicture
    /// The band behind the title; the title shows only while the band does.
    let titleMask: PictureInPictureTitleMask
    var onOpen: (SidebarItemID) -> Void = { _ in }

    let model = PictureInPictureTitleModel()
    private var panelStorage: NSPanel?
    private weak var window: NSWindow?
    private(set) var itemID: SidebarItemID?
    private var faviconData: Data?
    private var wasInside = false
    private var timer: Timer?
    private var observers: [any NSObjectProtocol] = []
    private var identifying: Task<Void, Never>?
    private var isShown = false
    /// The last label frame found, relative to the window's top-left corner, and the window size it
    /// was found at; used when Chromium's accessibility tree briefly doesn't expose the label.
    private var cachedLabelOffset: CGPoint?   // x: from window.minX, y: from window.maxY down to frame.maxY
    private var cachedLabelSize: CGSize?
    private var cachedWindowSize: CGSize?

    init(tabs: TabManager, center: MediaCenter, pip: AutoPictureInPicture, titleMask: PictureInPictureTitleMask) {
        self.tabs = tabs
        self.center = center
        self.pip = pip
        self.titleMask = titleMask
        titleMask.onVisibilityChange = { [weak self] _ in self?.updateVisibility() }
    }

    func start() {
        guard observers.isEmpty else { return }
        let changes = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
        ]
        observers = changes.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let window = notification.object as? NSWindow else { return }
                MainActor.assumeIsolated { self?.windowChanged(window) }
            }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                guard let self, window === self.window else { return }
                self.detach()
            }
        })
    }

    private func windowChanged(_ window: NSWindow) {
        guard PictureInPictureCorners.isPictureInPicture(window) else { return }
        if window.isVisible {
            attach(to: window)
        } else if window === self.window {
            detach()
        }
    }

    private var panel: NSPanel {
        if let panelStorage { return panelStorage }
        // Activating, like Chromium's own floating window: clicking the title is asking to go
        // back to Keystone, and macOS ignores a later NSApp.activate() from a background app.
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = PictureInPictureTitleHostingView(rootView: PictureInPictureTitleView(model: model))
        panelStorage = panel
        return panel
    }

    private func attach(to window: NSWindow) {
        if window === self.window {
            layout()
            return
        }
        detach()
        self.window = window
        model.open = { [weak self] in self?.openTab() }
        window.addChildWindow(panel, ordered: .above)
        panel.orderOut(nil)
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func detach() {
        timer?.invalidate()
        timer = nil
        identifying?.cancel()
        identifying = nil
        if let panelStorage {
            window?.removeChildWindow(panelStorage)
            panelStorage.orderOut(nil)
            panelStorage.alphaValue = 0
            panelStorage.ignoresMouseEvents = true
        }
        isShown = false
        window = nil
        itemID = nil
        faviconData = nil
        model.favicon = nil
        wasInside = false
        cachedLabelOffset = nil
        cachedLabelSize = nil
        cachedWindowSize = nil
    }

    private func tick() {
        guard let window else {
            detach()
            return
        }
        let inside = window.frame.contains(NSEvent.mouseLocation)
        if inside && !wasInside { identifyTab() }
        wasInside = inside
        layout()
    }

    /// Finds the tab whose video is in the floating window; another video may have taken it over.
    private func identifyTab() {
        identifying?.cancel()
        identifying = Task { [weak self] in
            guard let self else { return }
            var candidates: [SidebarItemID] = []
            func add(_ id: SidebarItemID) { if !candidates.contains(id) { candidates.append(id) } }
            pip.poppedOut.forEach(add)
            center.entries.filter { $0.value.hasVideo }.keys.forEach(add)
            tabs.tabStates.filter { $0.value.hasVideoPlaying }.keys.forEach(add)

            var found: SidebarItemID?
            for id in candidates {
                guard let tab = tabs.liveTab(for: id) else { continue }
                let isInPictureInPicture = try? await tab.executeJavaScript("!!document.pictureInPictureElement") as? Bool
                if Task.isCancelled { return }
                if isInPictureInPicture == true {
                    found = id
                    break
                }
            }
            if found == nil, pip.poppedOut.count == 1 { found = pip.poppedOut.first }
            itemID = found
            layout()
        }
    }

    private func currentTitle() -> (title: String, faviconData: Data?)? {
        guard let id = itemID else { return nil }
        let entry = center.entries[id]
        let state = tabs.tabStates[id]
        var title = entry?.displayTitle ?? ""
        if title.isEmpty { title = state?.title ?? "" }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return (title, entry?.faviconData ?? state?.faviconData)
    }

    /// Where the title goes: Chromium's label frame, or the last one found (kept relative to the
    /// window) when the accessibility lookup misses, so a brief miss doesn't hide the title.
    private func titleFrame(in window: NSWindow) -> NSRect? {
        let windowFrame = window.frame
        if let frame = originLabelFrame(in: window) {
            cachedLabelOffset = CGPoint(x: frame.minX - windowFrame.minX, y: windowFrame.maxY - frame.maxY)
            cachedLabelSize = frame.size
            cachedWindowSize = windowFrame.size
            return frame
        }
        guard let offset = cachedLabelOffset, let size = cachedLabelSize, let windowSize = cachedWindowSize else {
            return nil
        }
        // The label's right edge follows Chromium's buttons, which are anchored on the right.
        let width = size.width + (windowFrame.width - windowSize.width)
        guard width >= Self.minimumWidth else { return nil }
        let maxY = windowFrame.maxY - offset.y
        return NSRect(x: windowFrame.minX + offset.x, y: maxY - size.height, width: width, height: size.height)
    }

    /// Positions the panel and updates its content; showing and hiding is updateVisibility's job.
    private func layout() {
        guard let window else { return }
        let frame = titleFrame(in: window)
        if let frame {
            let old = panel.frame
            if abs(old.minX - frame.minX) > 0.5 || abs(old.minY - frame.minY) > 0.5
                || abs(old.width - frame.width) > 0.5 || abs(old.height - frame.height) > 0.5 {
                panel.setFrame(frame, display: true)
            }
        }
        if let current = currentTitle() {
            if model.title != current.title { model.title = current.title }
            if faviconData != current.faviconData {
                faviconData = current.faviconData
                model.favicon = current.faviconData.flatMap(NSImage.init(data:))
            }
        }
        updateVisibility(hasFrame: frame != nil)
    }

    /// The only place that decides whether the title shows: with the band, and only when there is
    /// somewhere to put it and something to say.
    private func updateVisibility() {
        guard let window else { return }
        updateVisibility(hasFrame: titleFrame(in: window) != nil)
    }

    private func updateVisibility(hasFrame: Bool) {
        guard window != nil else { return }
        setShown(titleMask.isMaskVisible && hasFrame && cachedLabelSize != nil && currentTitle() != nil)
    }

    /// Fades the panel in or out with the same timing as PictureInPictureTitleMask's band. A hidden
    /// panel is click-through, then ordered out once its fade ends.
    private func setShown(_ shown: Bool) {
        guard shown != isShown, let panel = panelStorage else { return }
        isShown = shown
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shown {
            panel.orderFront(nil)
            panel.ignoresMouseEvents = false
            if reduceMotion {
                panel.alphaValue = 1
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = PictureInPictureTitleMask.fadeDuration
                context.timingFunction = CAMediaTimingFunction(name: .linear)
                panel.animator().alphaValue = 1
            }
            return
        }
        panel.ignoresMouseEvents = true
        if reduceMotion {
            panel.alphaValue = 0
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = PictureInPictureTitleMask.fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Shown again during the fade: keep it ordered in.
                guard let self, !self.isShown else { return }
                panel.orderOut(nil)
            }
        })
    }

    private func openTab() {
        guard let id = itemID else { return }
        onOpen(id)
        isShown = false
        panelStorage?.ignoresMouseEvents = true
        panelStorage?.alphaValue = 0
        panelStorage?.orderOut(nil)
    }
}

// MARK: - Chromium's accessibility tree

extension PictureInPictureTitle {
    /// Where Chromium draws the site name (with its favicon), up to its buttons, in screen coordinates.
    private func originLabelFrame(in window: NSWindow) -> NSRect? {
        let elements = Self.accessibilityElements(of: window)
        let windowFrame = window.frame
        let topBand = windowFrame.maxY - windowFrame.height * 0.25
        guard let label = elements.first(where: { element in
            guard element.accessibilityRole() == .staticText else { return false }
            let frame = element.accessibilityFrame()
            return frame.midY >= topBand && frame.minX < windowFrame.midX && !Self.text(of: element).isEmpty
        }) else { return nil }

        let labelFrame = label.accessibilityFrame()
        func sameRow(_ frame: NSRect) -> Bool { frame.maxY > labelFrame.minY && frame.minY < labelFrame.maxY }
        var frame = labelFrame
        for element in elements where element.accessibilityRole() == .image {
            let imageFrame = element.accessibilityFrame()
            if sameRow(imageFrame) && imageFrame.maxX <= labelFrame.minX + 1 { frame = frame.union(imageFrame) }
        }
        let buttonX = elements
            .filter { $0.accessibilityRole() == .button }
            .map { $0.accessibilityFrame() }
            .filter { sameRow($0) && $0.minX >= labelFrame.maxX - 1 }
            .map(\.minX)
            .min()
        let rightEdge = buttonX.map { $0 - Self.buttonGap } ?? windowFrame.maxX - Self.buttonsFallbackWidth
        // Start at the window's leading edge so Chromium's favicon is covered even if it is not in
        // the accessibility tree.
        frame.origin.x = min(frame.minX, windowFrame.minX + Self.leadingInset)
        frame.size.width = rightEdge - frame.minX
        frame = frame.insetBy(dx: 0, dy: -3)
        if frame.height < Self.minimumHeight {
            frame = frame.insetBy(dx: 0, dy: -(Self.minimumHeight - frame.height) / 2)
        }
        // Stay inside the window's top edge.
        if frame.maxY > windowFrame.maxY { frame.origin.y = windowFrame.maxY - frame.height }
        guard frame.width >= Self.minimumWidth else { return nil }
        return frame
    }

    /// The window's accessibility tree, breadth-first and capped.
    private static func accessibilityElements(of window: NSWindow) -> [any NSAccessibilityProtocol] {
        var queue: [Any] = window.contentView?.accessibilityChildren() ?? []
        var elements: [any NSAccessibilityProtocol] = []
        var index = 0
        while index < queue.count, elements.count < maxElements {
            let next = queue[index]
            index += 1
            guard let element = next as? any NSAccessibilityProtocol else { continue }
            elements.append(element)
            if let children = element.accessibilityChildren() { queue.append(contentsOf: children) }
        }
        return elements
    }

    /// Chromium may put the text in the value or the label; either works.
    private static func text(of element: any NSAccessibilityProtocol) -> String {
        if let value = element.accessibilityValue() as? String, !value.isEmpty { return value }
        return element.accessibilityLabel() ?? ""
    }
}
