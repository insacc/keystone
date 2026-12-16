import AppKit

/// Keeps the floating video window in a corner of its screen: wherever the user drops it,
/// it slides to the nearest one. Chromium owns that window and leaves it where it was dropped.
@MainActor
final class PictureInPictureCorners {
    /// Chromium's class for the window; CEF has no API that returns it.
    private static let windowClassName = "NativeWidgetMacFramelessNSWindow"
    private static let leftMouseButton = 1 << 0

    private var observers: [any NSObjectProtocol] = []
    private var settling: Task<Void, Never>?

    func start() {
        guard observers.isEmpty else { return }
        observers = [NSWindow.didMoveNotification, NSWindow.didResizeNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let window = notification.object as? NSWindow else { return }
                MainActor.assumeIsolated { self?.frameChanged(of: window) }
            }
        }
    }

    /// The frame, at the same size, in the corner of `visibleFrame` nearest to `frame`.
    static func cornerFrame(for frame: NSRect, in visibleFrame: NSRect) -> NSRect {
        let freeWidth = visibleFrame.width - frame.width
        let freeHeight = visibleFrame.height - frame.height
        // Chromium's own margin for the window's first position.
        let margin = max(0, ((freeWidth + freeHeight) / 2 * 0.02).rounded(.down))
        let isLeft = frame.midX < visibleFrame.midX
        let isBottom = frame.midY < visibleFrame.midY
        return NSRect(
            x: isLeft ? visibleFrame.minX + margin : visibleFrame.maxX - frame.width - margin,
            y: isBottom ? visibleFrame.minY + margin : visibleFrame.maxY - frame.height - margin,
            width: frame.width,
            height: frame.height
        )
    }

    private static func isPictureInPicture(_ window: NSWindow) -> Bool {
        window.className == windowClassName && window.level == .floating && window.parent == nil
    }

    /// Waits until the window is still and the mouse button is up. The window server runs the
    /// drag, so a mouse-up event may never arrive.
    private func frameChanged(of window: NSWindow) {
        guard Self.isPictureInPicture(window) else { return }
        settling?.cancel()
        settling = Task { [weak self, weak window] in
            repeat {
                try? await Task.sleep(for: .milliseconds(80))
                if Task.isCancelled { return }
            } while NSEvent.pressedMouseButtons & Self.leftMouseButton != 0
            guard let self, let window else { return }
            self.moveToCorner(window)
        }
    }

    private func moveToCorner(_ window: NSWindow) {
        guard window.isVisible, let screen = window.screen ?? NSScreen.main else { return }
        let target = Self.cornerFrame(for: window.frame, in: screen.visibleFrame)
        // Already there. This also ends the cycle started by our own move.
        guard abs(target.minX - window.frame.minX) > 1 || abs(target.minY - window.frame.minY) > 1 else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.setFrame(target, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(target, display: true)
        }
    }
}
