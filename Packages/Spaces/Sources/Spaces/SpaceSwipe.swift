import AppKit
import AppShell

/// Two-finger horizontal swipe over the sidebar: the sidebar content follows
/// the fingers, then snaps to the next / previous space or back, like Arc.
@MainActor
final class SpaceSwipe {
    /// Where a released swipe goes.
    enum Outcome: Equatable {
        /// Back to the current space.
        case cancel
        /// To the space `offset` away (-1 previous, +1 next).
        case move(Int)
    }

    /// Past this fraction of the width (or a quick flick) the swipe commits.
    nonisolated static let threshold: CGFloat = 0.28
    nonisolated static let flickVelocity: CGFloat = 900
    /// Drag past the first / last space is damped by this factor.
    nonisolated static let rubberBand: CGFloat = 0.25

    /// The content offset for a finger travel; positive moves content right (towards the previous space).
    nonisolated static func offset(for travel: CGFloat, hasPrevious: Bool, hasNext: Bool) -> CGFloat {
        if travel > 0, !hasPrevious { return travel * rubberBand }
        if travel < 0, !hasNext { return travel * rubberBand }
        return travel
    }

    nonisolated static func outcome(travel: CGFloat, velocity: CGFloat, width: CGFloat,
                                    hasPrevious: Bool, hasNext: Bool) -> Outcome {
        guard width > 0 else { return .cancel }
        let far = abs(travel) > width * threshold
        let flick = abs(velocity) > flickVelocity && velocity.sign == travel.sign
        guard far || flick else { return .cancel }
        if travel > 0, hasPrevious { return .move(-1) }
        if travel < 0, hasNext { return .move(1) }
        return .cancel
    }

    private weak var shell: Shell?
    private let controller: SpacesController
    private var monitor: Any?
    private var candidate = false
    private var tracking = false
    private var animating = false
    private var travel: CGFloat = 0
    private var velocity: CGFloat = 0
    private var lastTimestamp: TimeInterval = 0

    init(shell: Shell, controller: SpacesController) {
        self.shell = shell
        self.controller = controller
    }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self.map { $0.handle(event) == nil } ?? false }
            return consumed ? nil : event
        }
    }

    func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private var content: NSView? { shell?.windowController?.sidebarContentView }

    /// Not while a swipe settles, nor over the open Library.
    var acceptsSwipe: Bool { !animating && shell?.registry.library.isPresented != true }

    private func handle(_ event: NSEvent) -> NSEvent? {
        // Momentum after a tracked swipe belongs to it.
        if event.phase.isEmpty, !event.momentumPhase.isEmpty { return (tracking || animating) ? nil : event }
        guard event.hasPreciseScrollingDeltas, let view = content, view.window === event.window,
              let container = view.superview else { return event }
        var delta = event.scrollingDeltaX
        if !event.isDirectionInvertedFromDevice { delta = -delta }
        switch event.phase {
        case .began, .mayBegin:
            candidate = acceptsSwipe && container.bounds.contains(container.convert(event.locationInWindow, from: nil))
            tracking = false
            travel = 0
            velocity = 0
            lastTimestamp = event.timestamp
            return event
        case .changed:
            return track(event, delta: delta, view: view, container: container) ? nil : event
        case .ended, .cancelled:
            candidate = false
            guard tracking else { return event }
            tracking = false
            finish(view, cancelled: event.phase == .cancelled)
            return nil
        default:
            return tracking ? nil : event
        }
    }

    /// Starts or continues tracking; true when the event is the swipe's.
    private func track(_ event: NSEvent, delta: CGFloat, view: NSView, container: NSView) -> Bool {
        if !tracking {
            let horizontal = abs(event.scrollingDeltaX), vertical = abs(event.scrollingDeltaY)
            guard candidate, horizontal > vertical * 1.5, horizontal > 2 else {
                if vertical > horizontal { candidate = false }
                return false
            }
            tracking = true
            container.wantsLayer = true
            container.layer?.masksToBounds = true
        }
        travel += delta
        velocity = delta / CGFloat(max(event.timestamp - lastTimestamp, 0.001))
        lastTimestamp = event.timestamp
        view.frame.origin.x = Self.offset(for: travel, hasPrevious: controller.tabs.adjacentSpace(-1) != nil,
                                          hasNext: controller.tabs.adjacentSpace(1) != nil)
        postProgress(offset: view.frame.origin.x, width: view.bounds.width)
        return true
    }

    /// Lets themes follow the fingers (content moving left is the next space).
    private func postProgress(offset: CGFloat, width: CGFloat) {
        guard let source = controller.tabs.activeSpaceID, width > 0,
              let destination = controller.tabs.adjacentSpace(offset < 0 ? 1 : -1) else { return }
        SpaceTransition(source: source, destination: destination, fraction: Double(abs(offset) / width)).post()
    }

    private func finish(_ view: NSView, cancelled: Bool) {
        let width = view.bounds.width
        let outcome = cancelled ? .cancel : Self.outcome(
            travel: travel, velocity: velocity, width: width,
            hasPrevious: controller.tabs.adjacentSpace(-1) != nil, hasNext: controller.tabs.adjacentSpace(1) != nil)
        animating = true
        guard case .move(let step) = outcome, let target = controller.tabs.adjacentSpace(step) else {
            postProgress(offset: 0, width: width)  // back to the current space's colours
            slide(view, to: 0, duration: 0.18) { [weak self] in self?.animating = false }
            return
        }
        // Out the side the fingers went, switch, then in from the other side.
        slide(view, to: step > 0 ? -width : width, duration: 0.14) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.controller.switchTo(target)
                view.frame.origin.x = step > 0 ? width : -width
                self.slide(view, to: 0, duration: 0.18) { [weak self = self] in self?.animating = false }
            }
        }
    }

    private func slide(_ view: NSView, to x: CGFloat, duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.animator().frame.origin.x = x
        } completionHandler: {
            MainActor.assumeIsolated { completion() }
        }
    }
}
