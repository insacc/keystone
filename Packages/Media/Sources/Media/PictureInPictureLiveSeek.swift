import AppKit
import AppShell
import BrowserCore
import SwiftUI

/// Adds 10-second rewind and forward buttons to the floating video window for live video.
/// Chromium draws its own, but hides them whenever the media is live (`is_live_ = duration.is_max()`
/// in `video_overlay_window_views.cc`), so these are native non-activating child panels in the same
/// place, shown only while the video is live and has a seekable (DVR) range.
@MainActor
final class PictureInPictureLiveSeek {
    // From Chromium's `video_overlay_window_views.cc` and `overlay/constants.h`; recheck them
    // whenever `cef.version` changes.
    private static let topControlsHeight: CGFloat = 34     // kTopControlsHeight
    private static let bottomControlsHeight: CGFloat = 64  // kBottomControlsHeight
    private static let centerButtonSize: CGFloat = 48      // kCenterButtonSize (play/pause)
    private static let centerControlMargin: CGFloat = 16   // kCenterControlMargin
    private static let buttonSize: CGFloat = 28            // kActionButtonSize
    static let seekSeconds: Double = 10                    // kSeekTime
    private static let tickInterval: TimeInterval = 0.1
    private static let probeInterval: TimeInterval = 1

    /// Mirrors Chromium's own rule (live = infinite duration), and requires a seekable window.
    static let liveScript = """
    (() => {
      const video = document.pictureInPictureElement;
      if (!(video instanceof HTMLVideoElement) || video.duration !== Infinity) return false;
      const ranges = video.seekable;
      return ranges.length > 0 && ranges.end(ranges.length - 1) - ranges.start(0) > 1;
    })()
    """

    static func seekScript(by seconds: Double) -> String {
        """
        ((delta) => {
          const video = document.pictureInPictureElement;
          if (!(video instanceof HTMLVideoElement)) return false;
          const ranges = video.seekable;
          if (ranges.length === 0) return false;
          const start = ranges.start(0), end = ranges.end(ranges.length - 1);
          video.currentTime = Math.min(Math.max(video.currentTime + delta, start), end);
          return true;
        })(\(seconds))
        """
    }

    let tabs: TabManager
    /// Knows which tab's video is in the floating window.
    let title: PictureInPictureTitle
    /// The buttons show only while the band (and so Chromium's controls) does.
    let titleMask: PictureInPictureTitleMask

    let backModel = PictureInPictureSeekButtonModel(isForward: false)
    let forwardModel = PictureInPictureSeekButtonModel(isForward: true)
    private var backPanelStorage: NSPanel?
    private var forwardPanelStorage: NSPanel?
    private weak var window: NSWindow?
    private var timer: Timer?
    private var observers: [any NSObjectProtocol] = []
    private var probing: Task<Void, Never>?
    private var seeking: Task<Void, Never>?
    private var isLive = false
    private var probedItemID: SidebarItemID?
    private var lastProbe: TimeInterval = 0
    private var wasInside = false
    private var isShown = false

    init(tabs: TabManager, title: PictureInPictureTitle, titleMask: PictureInPictureTitleMask) {
        self.tabs = tabs
        self.title = title
        self.titleMask = titleMask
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

    private var backPanel: NSPanel {
        if let backPanelStorage { return backPanelStorage }
        let panel = Self.panel(model: backModel)
        backPanelStorage = panel
        return panel
    }

    private var forwardPanel: NSPanel {
        if let forwardPanelStorage { return forwardPanelStorage }
        let panel = Self.panel(model: forwardModel)
        forwardPanelStorage = panel
        return panel
    }

    private var panels: [NSPanel] {
        [backPanelStorage, forwardPanelStorage].compactMap { $0 }
    }

    private static func panel(model: PictureInPictureSeekButtonModel) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = PictureInPictureSeekButtonHostingView(rootView: PictureInPictureSeekButtonView(model: model))
        return panel
    }

    private func attach(to window: NSWindow) {
        if window === self.window {
            layout()
            return
        }
        detach()
        self.window = window
        backModel.action = { [weak self] in self?.seek(by: -Self.seekSeconds) }
        forwardModel.action = { [weak self] in self?.seek(by: Self.seekSeconds) }
        for panel in [backPanel, forwardPanel] {
            window.addChildWindow(panel, ordered: .above)
            panel.orderOut(nil)
        }
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func detach() {
        timer?.invalidate()
        timer = nil
        probing?.cancel()
        probing = nil
        seeking?.cancel()
        seeking = nil
        for panel in panels {
            window?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.alphaValue = 0
        }
        window = nil
        isLive = false
        probedItemID = nil
        isShown = false
        wasInside = false
    }

    private func tick() {
        guard let window else {
            detach()
            return
        }
        let inside = window.frame.contains(NSEvent.mouseLocation)
        let now = ProcessInfo.processInfo.systemUptime
        let entered = inside && !wasInside
        let tabChanged = title.itemID != probedItemID
        let isDue = titleMask.isMaskVisible && now - lastProbe >= Self.probeInterval
        if entered || tabChanged || isDue { probe() }
        wasInside = inside
        layout()
    }

    /// Asks the page whether the floating video is live and can be seeked.
    private func probe() {
        probing?.cancel()
        let id = title.itemID
        // Set before the script runs, so ticks meanwhile don't start the probe again.
        probedItemID = id
        lastProbe = ProcessInfo.processInfo.systemUptime
        probing = Task { [weak self] in
            guard let self else { return }
            var live = false
            if let id, let tab = tabs.liveTab(for: id) {
                let result = try? await tab.executeJavaScript(Self.liveScript) as? Bool
                live = result == true
            }
            if Task.isCancelled { return }
            isLive = live
            probedItemID = id
            lastProbe = ProcessInfo.processInfo.systemUptime
            layout()
        }
    }

    private func seek(by seconds: Double) {
        guard let id = title.itemID, let tab = tabs.liveTab(for: id) else { return }
        seeking?.cancel()
        seeking = Task {
            _ = try? await tab.executeJavaScript(Self.seekScript(by: seconds))
        }
    }

    private func layout() {
        guard let window else { return }
        let backPanel = backPanel
        let forwardPanel = forwardPanel
        let frame = window.frame
        let middleHeight = frame.height - Self.topControlsHeight - Self.bottomControlsHeight
        guard isLive, title.itemID != nil, middleHeight >= Self.buttonSize else {
            isShown = false
            for panel in [backPanel, forwardPanel] {
                panel.alphaValue = 0
                panel.orderOut(nil)
            }
            return
        }
        let middleY = frame.minY + Self.bottomControlsHeight + middleHeight / 2
        let offset = Self.centerButtonSize / 2 + Self.centerControlMargin + Self.buttonSize
        let leftFrame = NSRect(x: frame.midX - offset, y: middleY - Self.buttonSize / 2,
                               width: Self.buttonSize, height: Self.buttonSize)
        let rightFrame = NSRect(x: frame.midX + Self.centerButtonSize / 2 + Self.centerControlMargin,
                                y: middleY - Self.buttonSize / 2,
                                width: Self.buttonSize, height: Self.buttonSize)
        // Chromium mirrors these in right-to-left locales.
        let isRightToLeft = NSApp.userInterfaceLayoutDirection == .rightToLeft
        let backFrame = isRightToLeft ? rightFrame : leftFrame
        let forwardFrame = isRightToLeft ? leftFrame : rightFrame
        for (panel, target) in [(backPanel, backFrame), (forwardPanel, forwardFrame)] {
            let old = panel.frame
            if abs(old.minX - target.minX) > 0.5 || abs(old.minY - target.minY) > 0.5
                || abs(old.width - target.width) > 0.5 || abs(old.height - target.height) > 0.5 {
                panel.setFrame(target, display: true)
            }
            panel.orderFront(nil)
        }
        // Follow the band, so the buttons come and go with Chromium's controls.
        setShown(titleMask.isMaskVisible)
    }

    /// Fades both panels in or out with the same timing as PictureInPictureTitleMask's band.
    private func setShown(_ shown: Bool) {
        let panels = panels
        guard shown != isShown, !panels.isEmpty else { return }
        isShown = shown
        let alpha: CGFloat = shown ? 1 : 0
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panels.forEach { $0.alphaValue = alpha }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = PictureInPictureTitleMask.fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            panels.forEach { $0.animator().alphaValue = alpha }
        }
    }
}
