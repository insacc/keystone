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
    public static let cornerRadius: CGFloat = 10

    /// A hairline edge keeps a card visible when its page is as dark as the frame.
    public static func hairline(for appearance: NSAppearance) -> NSColor {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.1) : NSColor.black.withAlphaComponent(0.08)
    }
}

/// The content region: the active tab's view floats inside it with an inset,
/// rounded corners and a soft shadow. A crashed tab shows a native notice.
@MainActor
final class PageContainerView: NSView {
    static let inset: CGFloat = 8
    static let cornerRadius = PageCard.cornerRadius

    /// Draws the shadow; `clip` rounds the page's corners.
    private let shadowView = NSView()
    let clip = NSView()
    private let crashView = CrashedPageView()
    private weak var pageView: NSView?

    /// Called when the pointer reaches the left edge while `watchesLeftEdge` is on.
    var onLeftEdgeHover: (() -> Void)?
    var watchesLeftEdge = false {
        didSet {
            edgeStrip.isHidden = !watchesLeftEdge
            if watchesLeftEdge { addSubview(edgeStrip, positioned: .above, relativeTo: nil) }
        }
    }
    private lazy var edgeStrip = EdgeHoverView { [weak self] in self?.onLeftEdgeHover?() }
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
        shadowView.layer?.cornerRadius = Self.cornerRadius
        shadowView.shadow = {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
            return shadow
        }()
        clip.wantsLayer = true
        clip.layer?.cornerRadius = Self.cornerRadius
        clip.layer?.masksToBounds = true
        clip.layer?.borderWidth = 1
        clip.setAccessibilityIdentifier("page")
        crashView.isHidden = true
        // The frame around the page is the sidebar's surface: the same translucent
        // material under the space's theme, so sidebar and frame read as one (Arc).
        let material = NSVisualEffectView(frame: bounds)
        material.material = .sidebar
        material.blendingMode = .behindWindow
        material.state = .followsWindowActiveState
        material.autoresizingMask = [.width, .height]
        for view in [material, ThemedBackgroundView(frame: bounds), shadowView, clip, topBar] { addSubview(view) }
        clip.addSubview(crashView)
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
        topBar.frame = NSRect(x: 0, y: isFlipped ? 0 : bounds.height - Self.inset,
                              width: bounds.width, height: Self.inset)
        edgeStrip.frame = NSRect(x: 0, y: 0, width: EdgeHoverView.width, height: bounds.height)
    }

    /// Shows `view` (the active tab's) or nothing.
    func show(_ view: NSView?, crashed: Bool) {
        if pageView !== view {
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
        clip.layer?.cornerRadius = drawsOwnCards ? 0 : Self.cornerRadius
    }

    /// Whether the card (shadow and rounded page) is on screen.
    var isCardVisible: Bool { !clip.isHidden && !shadowView.isHidden }

    var isShowingCrash: Bool { !crashView.isHidden }
    var currentPageView: NSView? { pageView }
}

/// A thin transparent strip that reports the pointer entering it. It sits above
/// the page (a sibling, not over web content's own view tree) only while the
/// sidebar is hidden.
@MainActor
final class EdgeHoverView: NSView {
    static let width: CGFloat = 6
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

/// Holds the sidebar while it is revealed over the page; reports the pointer leaving.
/// The sidebar sits on `card`, which slides in from the left inside this view's clip.
@MainActor
final class PeekContainerView: NSView {
    static let slideDuration: TimeInterval = 0.2

    private let card = NSVisualEffectView()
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseExited(with event: NSEvent) {
        // Menus and drags opened from the sidebar keep it open.
        guard NSEvent.pressedMouseButtons == 0 else { return }
        onExit()
    }
}

/// "This page crashed" with a Reload button.
@MainActor
final class CrashedPageView: NSView {
    var onReload: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Palette.contentBackground.cgColor
        let icon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle",
                                              accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 36, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: "This page crashed")
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        let button = NSButton(title: "Reload", target: self, action: #selector(reload))
        button.bezelStyle = .push
        button.keyEquivalent = "\r"
        let stack = NSStackView(views: [icon, title, button])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityIdentifier("crashed-page")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.contentBackground.cgColor
        }
    }

    @objc private func reload() { onReload?() }
}
