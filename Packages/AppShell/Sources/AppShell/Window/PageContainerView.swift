import AppKit
import DesignSystem
import EngineKit

/// A page view that draws its own rounded cards (Split View), so the page area
/// leaves out its single card and the themed frame shows between them.
@MainActor
public protocol DrawsOwnPageCards: NSView {}

/// The look shared by every page card: the single one here and Split View's panes.
@MainActor
public enum PageCard {
    public static let cornerRadius: CGFloat = CornerRadius.card

    /// A hairline edge keeps a card visible when its page is as dark as the frame.
    public static func hairline(for appearance: NSAppearance) -> NSColor {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.1) : NSColor.black.withAlphaComponent(0.08)
    }
}

/// The content region: the active tab's view floats inside it with an inset,
/// rounded corners and a soft shadow. A crashed tab, or one whose page another
/// window shows, gets a native notice.
@MainActor
final class PageContainerView: NSView {
    static let inset: CGFloat = 8
    static let cornerRadius = PageCard.cornerRadius

    /// Draws the shadow; `clip` rounds the page's corners.
    private let shadowView = NSView()
    let clip = NSView()
    private let crashView = CrashedPageView()
    let elsewhereView = ShownElsewhereView()
    private weak var pageView: NSView?
    /// Fills the card while no page or notice does.
    var emptyView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let emptyView else { return }
            emptyView.frame = clip.bounds
            clip.addSubview(emptyView, positioned: .below, relativeTo: crashView)
            updateEmptyView()
        }
    }

    /// Called when the pointer reaches the left edge while `watchesLeftEdge` is on.
    var onLeftEdgeHover: (() -> Void)?
    var watchesLeftEdge = false {
        didSet {
            edgeStrip.isHidden = !watchesLeftEdge
            if watchesLeftEdge { addSubview(edgeStrip, positioned: .above, relativeTo: nil) }
        }
    }
    private lazy var edgeStrip = EdgeHoverView { [weak self] in self?.onLeftEdgeHover?() }
    /// How far past the left side a pointer that left the page may be and still reveal
    /// the sidebar. A fast sweep skips over `edgeStrip`; its first point outside the page
    /// lands somewhere in this reach. It stays inside `PeekContainerView.leftTolerance`, so
    /// the first pointer check does not close a panel that just opened.
    static let leftExitReach: CGFloat = 50
    private var leftExitArea: NSTrackingArea?
    /// The margin above the card is title bar: drag moves, double-click zooms.
    let topBar = WindowDragView()

    var onReload: (() -> Void)? {
        get { crashView.onReload }
        set { crashView.onReload = newValue }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        shadowView.wantsLayer = true
        shadowView.layer?.backgroundColor = Palette.contentBackground.cgColor
        shadowView.layer?.applyCornerRadius(Self.cornerRadius)
        shadowView.shadow = {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
            return shadow
        }()
        clip.wantsLayer = true
        clip.layer?.applyCornerRadius(Self.cornerRadius)
        clip.layer?.masksToBounds = true
        clip.layer?.borderWidth = 1
        clip.setAccessibilityIdentifier("page")
        crashView.isHidden = true
        elsewhereView.isHidden = true
        // The frame around the page is the sidebar's surface: the same translucent
        // material under the space's theme, so sidebar and frame read as one (Arc).
        let material = NSVisualEffectView(frame: bounds)
        material.material = .sidebar
        material.blendingMode = .behindWindow
        material.state = .followsWindowActiveState
        material.autoresizingMask = [.width, .height]
        for view in [material, ThemedBackgroundView(frame: bounds), shadowView, clip, topBar] { addSubview(view) }
        clip.addSubview(crashView)
        clip.addSubview(elsewhereView)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Layer colours are resolved once; re-resolve them when light/dark changes.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            shadowView.layer?.backgroundColor = Palette.contentBackground.cgColor
            clip.layer?.borderColor = PageCard.hairline(for: effectiveAppearance).cgColor
        }
    }

    /// The page's frame inside this view.
    var pageFrame: NSRect { bounds.insetBy(dx: Self.inset, dy: Self.inset) }

    override func layout() {
        super.layout()
        shadowView.frame = pageFrame
        clip.frame = pageFrame
        pageView?.frame = clip.bounds
        crashView.frame = clip.bounds
        elsewhereView.frame = clip.bounds
        emptyView?.frame = clip.bounds
        topBar.frame = NSRect(x: 0, y: isFlipped ? 0 : bounds.height - Self.inset,
                              width: bounds.width, height: Self.inset)
        edgeStrip.frame = NSRect(x: 0, y: 0, width: EdgeHoverView.width, height: bounds.height)
    }

    /// Whether a pointer that left the page at `point` (this view's coordinates)
    /// went out through the left side: left of the page, within reach, and level with it.
    static func isLeftEdgeExit(_ point: NSPoint, bounds: NSRect) -> Bool {
        point.x < bounds.minX
            && point.x >= bounds.minX - leftExitReach
            && point.y >= bounds.minY && point.y <= bounds.maxY
    }

    /// Spans the whole view. Only `leftExitArea` is replaced, so areas other code adds survive.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let leftExitArea { removeTrackingArea(leftExitArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        leftExitArea = area
    }

    /// A pointer that skips the edge strip in one event still reveals the sidebar when it
    /// leaves through the left side. Exits from other areas (forwarded by subviews) go up the chain.
    override func mouseExited(with event: NSEvent) {
        guard event.trackingArea === leftExitArea else { return super.mouseExited(with: event) }
        guard watchesLeftEdge, NSEvent.pressedMouseButtons == 0,
              Self.isLeftEdgeExit(convert(event.locationInWindow, from: nil), bounds: bounds) else { return }
        onLeftEdgeHover?()
    }

    /// Shows `view` (the active tab's) or nothing.
    func show(_ view: NSView?, crashed: Bool) {
        elsewhereView.isHidden = true
        // Another window may have taken the view and given it back.
        if pageView !== view || (view != nil && view?.superview !== clip) {
            // Split View may already have moved the old view into one of its panes.
            if let pageView, pageView.superview === clip { pageView.removeFromSuperview() }
            pageView = view
            if let view {
                view.frame = clip.bounds
                view.autoresizingMask = [.width, .height]
                clip.addSubview(view, positioned: .below, relativeTo: crashView)
            }
        }
        crashView.isHidden = !crashed
        // The card stays when nothing is shown (an empty space), like Arc: same inset,
        // corners and shadow in every state. Split View's panes are cards themselves; set on
        // every call, so the single card comes back after a split.
        let drawsOwnCards = view is any DrawsOwnPageCards
        shadowView.isHidden = drawsOwnCards
        clip.layer?.borderWidth = drawsOwnCards ? 0 : 1
        clip.layer?.applyCornerRadius(drawsOwnCards ? CornerRadius.none : Self.cornerRadius)
        updateEmptyView()
    }

    private func updateEmptyView() {
        emptyView?.isHidden = pageView != nil || isShowingCrash || isShowingElsewhere
    }

    /// Says that the active tab's page is in another window; `onShowHere` brings it back.
    func showElsewhere(onShowHere: @escaping () -> Void) {
        show(nil, crashed: false)
        elsewhereView.onShowHere = onShowHere
        elsewhereView.isHidden = false
        updateEmptyView()
    }

    /// Whether the card (shadow and rounded page) is on screen.
    var isCardVisible: Bool { !clip.isHidden && !shadowView.isHidden }

    var isShowingCrash: Bool { !crashView.isHidden }
    var isShowingElsewhere: Bool { !elsewhereView.isHidden }
    var currentPageView: NSView? { pageView }
}

/// A thin transparent strip that reports the pointer entering it. It sits above
/// the page (a sibling, not over web content's own view tree) only while the
/// sidebar is hidden, and fills the margin beside the page.
@MainActor
final class EdgeHoverView: NSView {
    static let width: CGFloat = PageContainerView.inset
    private let onEnter: () -> Void

    init(onEnter: @escaping () -> Void) {
        self.onEnter = onEnter
        super.init(frame: .zero)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onEnter() }
}

/// Holds the sidebar while it is revealed over the page. Reports the pointer moving
/// away, but lets it overshoot past the left edge.
/// The sidebar sits on `card`, which slides in from the left inside this view's clip.
@MainActor
final class PeekContainerView: NSView {
    static let slideDuration: TimeInterval = 0.2
    /// How far past the panel's left side the pointer may go: people overshoot the window edge.
    static let leftTolerance: CGFloat = 60
    /// Covers the gap between the panel and the window's top and bottom edges.
    static let verticalTolerance: CGFloat = 8
    static let pointerCheckInterval: TimeInterval = 0.1

    private let card = NSVisualEffectView()
    private var pointerTimer: Timer?
    private let onExit: () -> Void
    private var isRevealed = false

    init(content: NSView, onExit: @escaping () -> Void) {
        self.onExit = onExit
        super.init(frame: .zero)
        card.material = .sidebar
        card.blendingMode = .behindWindow
        card.state = .active
        content.frame = card.bounds
        content.autoresizingMask = [.width, .height]
        card.addSubview(content)
        addSubview(card)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `card` is the only subview and is placed here: off to the left until revealed, then filling the bounds.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        card.frame = isRevealed ? bounds : bounds.offsetBy(dx: -bounds.width, dy: 0)
    }

    /// Slides the card in from the left edge (instantly with Reduce Motion).
    func slideIn() {
        guard !isRevealed else { return }
        isRevealed = true
        guard bounds.width > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            card.frame = bounds
            return
        }
        card.frame = bounds.offsetBy(dx: -bounds.width, dy: 0)
        // No overshoot: a spring would briefly open a transparent gap at the card's left edge.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.slideDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            card.animator().frame = bounds
        } completionHandler: { [weak self] in
            // The panel's shadow was computed while the card was off-screen.
            MainActor.assumeIsolated { self?.window?.invalidateShadow() }
        }
    }

    /// Whether the panel stays open with the pointer here (both in screen coordinates).
    static func keepsOpen(pointer: NSPoint, panelFrame: NSRect) -> Bool {
        NSRect(x: panelFrame.minX - leftTolerance,
               y: panelFrame.minY - verticalTolerance,
               width: panelFrame.width + leftTolerance,
               height: panelFrame.height + 2 * verticalTolerance).contains(pointer)
    }

    /// Watches the pointer only while the panel is up.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pointerTimer?.invalidate()
        pointerTimer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: Self.pointerCheckInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeIfPointerLeft() }
        }
        // Default mode only: the check pauses while a menu is open or a drag is tracked.
        RunLoop.main.add(timer, forMode: .default)
        pointerTimer = timer
    }

    private func closeIfPointerLeft() {
        guard let window, NSEvent.pressedMouseButtons == 0,
              !Self.keepsOpen(pointer: NSEvent.mouseLocation, panelFrame: window.frame) else { return }
        onExit()
    }
}

/// A symbol, a title and a button in the middle of the page card.
@MainActor
class PageNoticeView: NSView {
    init(symbol: String, title: String, buttonTitle: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Palette.contentBackground.cgColor
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 36, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 18, weight: .semibold)
        let button = NSButton(title: buttonTitle, target: self, action: #selector(buttonPressed))
        button.bezelStyle = .push
        button.keyEquivalent = "\r"
        let stack = NSStackView(views: [icon, label, button])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.contentBackground.cgColor
        }
    }

    @objc func buttonPressed() {}
}

/// "This page crashed" with a Reload button.
@MainActor
final class CrashedPageView: PageNoticeView {
    var onReload: (() -> Void)?

    init() {
        super.init(symbol: "exclamationmark.triangle", title: "This page crashed", buttonTitle: "Reload")
        setAccessibilityIdentifier("crashed-page")
    }

    override func buttonPressed() { onReload?() }
}

/// "This tab is open in another window" with a Show Here button.
@MainActor
final class ShownElsewhereView: PageNoticeView {
    var onShowHere: (() -> Void)?

    init() {
        super.init(symbol: "macwindow.on.rectangle", title: "This tab is open in another window",
                   buttonTitle: "Show Here")
        setAccessibilityIdentifier("shown-elsewhere")
    }

    override func buttonPressed() { onShowHere?() }
}
