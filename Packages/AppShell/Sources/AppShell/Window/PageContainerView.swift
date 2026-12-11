import AppKit
import DesignSystem
import EngineKit

/// The content region: the active tab's view floats inside it with an inset,
/// rounded corners and a soft shadow. A crashed tab shows a native notice.
@MainActor
final class PageContainerView: NSView {
    static let inset: CGFloat = 8
    static let cornerRadius: CGFloat = 10

    /// Draws the shadow; `clip` rounds the page's corners.
    private let shadowView = NSView()
    let clip = NSView()
    private let crashView = CrashedPageView()
    private weak var pageView: NSView?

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
        clip.setAccessibilityIdentifier("page")
        crashView.isHidden = true
        for view in [shadowView, clip] { addSubview(view) }
        clip.addSubview(crashView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The page's frame inside this view.
    var pageFrame: NSRect { bounds.insetBy(dx: Self.inset, dy: Self.inset) }

    override func layout() {
        super.layout()
        shadowView.frame = pageFrame
        clip.frame = pageFrame
        pageView?.frame = clip.bounds
        crashView.frame = clip.bounds
    }

    /// Shows `view` (the active tab's) or nothing.
    func show(_ view: NSView?, crashed: Bool) {
        if pageView !== view {
            pageView?.removeFromSuperview()
            pageView = view
            if let view {
                view.frame = clip.bounds
                view.autoresizingMask = [.width, .height]
                clip.addSubview(view, positioned: .below, relativeTo: crashView)
            }
        }
        crashView.isHidden = !crashed
        shadowView.isHidden = view == nil
        clip.isHidden = view == nil
    }

    var isShowingCrash: Bool { !crashView.isHidden }
    var currentPageView: NSView? { pageView }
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

    @objc private func reload() { onReload?() }
}
