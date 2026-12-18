import AppKit

/// Keeps the floating video window in a corner of its screen: wherever the user drops it,
/// it springs to the nearest one, carrying the speed it was let go with. Chromium owns that
/// window and leaves it where it was dropped.
@MainActor
final class PictureInPictureCorners: NSObject {
    /// Chromium's class for the window; CEF has no API that returns it.
    private static let windowClassName = "NativeWidgetMacFramelessNSWindow"
    private static let leftMouseButton = 1 << 0
    /// Time for the spring to cover most of the way. Critically damped: it never overshoots.
    private static let springResponse: TimeInterval = 0.32
    /// A snap still running after this jumps to the corner.
    private static let maxSnapDuration: TimeInterval = 1
    /// How far back the release speed is measured.
    private static let velocityWindow: TimeInterval = 0.1
    /// The fastest release speed carried into the spring, in points per second.
    private static let maxReleaseSpeed: CGFloat = 4000

    private var observers: [any NSObjectProtocol] = []
    private var settling: Task<Void, Never>?
    /// The running snap: the window, its target origin and the spring's state.
    private var snap: Snap?
    private var displayLink: CADisplayLink?
    /// Recent origins during a drag, newest last, to measure the release speed.
    private var samples: [(origin: NSPoint, time: TimeInterval)] = []

    private struct Snap {
        weak var window: NSWindow?
        let target: NSPoint
        /// The window's size when `target` was worked out.
        let size: NSSize
        /// The screen's visible frame: the spring never leaves it.
        let bounds: NSRect
        /// Position minus target.
        var offset: CGVector
        /// Points per second.
        var velocity: CGVector
        var elapsed: TimeInterval = 0
    }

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

    private static var isMouseDown: Bool { NSEvent.pressedMouseButtons & leftMouseButton != 0 }

    /// Snaps once the mouse button is up. The window server runs the drag, so a mouse-up
    /// event may never arrive: the button state is polled instead.
    private func frameChanged(of window: NSWindow) {
        guard Self.isPictureInPicture(window) else { return }
        let mouseDown = Self.isMouseDown
        if let snap, snap.window === window {
            // With the button up, this is the snap's own move: reacting would restart it.
            guard mouseDown else { return }
            // Grabbed again: the drag wins.
            stopSnap()
        }
        let now = ProcessInfo.processInfo.systemUptime
        samples.append((window.frame.origin, now))
        samples.removeAll { now - $0.time > Self.velocityWindow }
        settling?.cancel()
        settling = Task { [weak self, weak window] in
            var wasDragged = mouseDown
            // A drag snaps the moment the button comes up; other moves (Chromium placing
            // the window) wait until they stop.
            try? await Task.sleep(for: .milliseconds(mouseDown ? 16 : 80))
            while Self.isMouseDown {
                wasDragged = true
                try? await Task.sleep(for: .milliseconds(16))
                if Task.isCancelled { return }
            }
            if Task.isCancelled { return }
            guard let self, let window else { return }
            self.moveToCorner(window, withReleaseVelocity: wasDragged)
        }
    }

    private func moveToCorner(_ window: NSWindow, withReleaseVelocity: Bool) {
        guard window.isVisible, let screen = window.screen ?? NSScreen.main else { return }
        let origin = window.frame.origin
        let target = Self.cornerFrame(for: window.frame, in: screen.visibleFrame).origin
        // Already there.
        guard abs(target.x - origin.x) > 1 || abs(target.y - origin.y) > 1 else {
            samples = []
            return
        }
        stopSnap()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            samples = []
            window.setFrameOrigin(target)
            return
        }
        let velocity = withReleaseVelocity ? releaseVelocity() : .zero
        samples = []
        snap = Snap(window: window, target: target, size: window.frame.size, bounds: screen.visibleFrame,
                    offset: CGVector(dx: origin.x - target.x, dy: origin.y - target.y),
                    velocity: velocity)
        let link = window.displayLink(target: self, selector: #selector(step(_:)))
        // Common modes: it keeps running while an event-tracking loop runs.
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    /// The speed over the last samples, capped. Zero when there are too few: the window
    /// server may not post moves during a drag.
    private func releaseVelocity() -> CGVector {
        let now = ProcessInfo.processInfo.systemUptime
        let recent = samples.filter { now - $0.time <= Self.velocityWindow }
        guard let first = recent.first, let last = recent.last, last.time > first.time else { return .zero }
        let elapsed = last.time - first.time
        var velocity = CGVector(dx: (last.origin.x - first.origin.x) / elapsed,
                                dy: (last.origin.y - first.origin.y) / elapsed)
        let speed = hypot(velocity.dx, velocity.dy)
        if speed > Self.maxReleaseSpeed {
            velocity.dx *= Self.maxReleaseSpeed / speed
            velocity.dy *= Self.maxReleaseSpeed / speed
        }
        return velocity
    }

    /// One frame of the spring.
    @objc private func step(_ link: CADisplayLink) {
        guard var snap, let window = snap.window, window.isVisible else { return stopSnap() }
        let deltaTime = max(0, min(link.targetTimestamp - link.timestamp, 1.0 / 30))
        let omega = 2 * .pi / Self.springResponse
        // Closed-form critically damped spring, advanced by one frame.
        func advance(_ position: CGFloat, _ speed: CGFloat) -> (CGFloat, CGFloat) {
            let decay = exp(-omega * deltaTime)
            let next = (position + (speed + omega * position) * deltaTime) * decay
            let nextSpeed = (speed - omega * (speed + omega * position) * deltaTime) * decay
            return (next, nextSpeed)
        }
        (snap.offset.dx, snap.velocity.dx) = advance(snap.offset.dx, snap.velocity.dx)
        (snap.offset.dy, snap.velocity.dy) = advance(snap.offset.dy, snap.velocity.dy)
        snap.elapsed += deltaTime
        let settled = hypot(snap.offset.dx, snap.offset.dy) < 0.5 && hypot(snap.velocity.dx, snap.velocity.dy) < 5
        // Done by time or by settling, never by reaching `target`: the clamp below uses the
        // current size, so a window resized mid-snap may never land exactly on it.
        let isDone = settled || snap.elapsed >= Self.maxSnapDuration
        var origin = isDone
            ? snap.target
            : NSPoint(x: snap.target.x + snap.offset.dx, y: snap.target.y + snap.offset.dy)
        origin.x = min(max(origin.x, snap.bounds.minX), snap.bounds.maxX - window.frame.width)
        origin.y = min(max(origin.y, snap.bounds.minY), snap.bounds.maxY - window.frame.height)
        self.snap = snap
        // The origin only: a resize would make Chromium resize its compositor every frame.
        window.setFrameOrigin(origin)
        guard isDone else { return }
        stopSnap()
        // Chromium resized it mid-snap (moves with the button up are ignored then): the
        // corner for the new size differs. Snapping again ends: it only follows a resize.
        if window.frame.size != snap.size { moveToCorner(window, withReleaseVelocity: false) }
    }

    /// The only place the display link, which holds this object strongly, is released.
    private func stopSnap() {
        displayLink?.invalidate()
        displayLink = nil
        snap = nil
    }
}
