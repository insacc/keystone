import AppKit
import BrowserCore
import DesignSystem
import EngineKit

/// A link from a pinned tab or Favorite, previewed over the page: a dimmed
/// backdrop and a rounded card (about 85% of the page) with "Open as Tab"
/// and close. Esc or a click on the backdrop closes it.
@MainActor
final class PeekView: NSView {
    nonisolated static let share: CGFloat = 0.85
    static let headerHeight: CGFloat = 36

    let tab: any EngineTab
    private let card = NSView()
    private let header = NSView()
    private let domain = NSTextField(labelWithString: "")
    private let openButton = NSButton(title: "Open as Tab", target: nil, action: nil)
    private let closeButton = NSButton()
    private var stateTask: Task<Void, Never>?
    var onClose: (() -> Void)?
    var onOpenAsTab: (() -> Void)?

    init(tab: any EngineTab) {
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        card.wantsLayer = true
        card.layer?.applyCornerRadius(CornerRadius.panel)
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 1
        domain.font = .systemFont(ofSize: 13, weight: .semibold)
        domain.lineBreakMode = .byTruncatingMiddle
        openButton.bezelStyle = .rounded
        openButton.controlSize = .small
        openButton.target = self
        openButton.action = #selector(openClicked)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Peek")
        closeButton.bezelStyle = .accessoryBarAction
        closeButton.isBordered = false
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        for view in [domain, openButton, closeButton] { header.addSubview(view) }
        card.addSubview(header)
        card.addSubview(tab.view)
        addSubview(card)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        updateColors()
        setAccessibilityLabel("Peek")
        tab.setHidden(false)
        show(tab.state)
        stateTask = Task { [weak self, tab] in
            for await state in tab.stateUpdates() { self?.show(state) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Layer colours are resolved once; re-resolve them when light/dark changes.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            card.layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    /// The card's frame in a page of `size` (top-left origin).
    nonisolated static func cardFrame(in size: CGSize) -> CGRect {
        let width = (size.width * share).rounded()
        let height = (size.height * share).rounded()
        return CGRect(x: ((size.width - width) / 2).rounded(), y: ((size.height - height) / 2).rounded(),
                      width: width, height: height)
    }

    override func layout() {
        super.layout()
        card.frame = Self.cardFrame(in: bounds.size)
        let width = card.bounds.width
        header.frame = NSRect(x: 0, y: card.bounds.height - Self.headerHeight, width: width, height: Self.headerHeight)
        closeButton.frame = NSRect(x: width - 32, y: 8, width: 22, height: 20)
        let openWidth = openButton.fittingSize.width
        openButton.frame = NSRect(x: width - 40 - openWidth, y: 7, width: openWidth, height: 22)
        domain.frame = NSRect(x: 14, y: 9, width: max(width - openWidth - 70, 40), height: 18)
        tab.view.frame = NSRect(x: 0, y: 0, width: width, height: max(card.bounds.height - Self.headerHeight, 0))
    }

    private func show(_ state: TabState) {
        domain.stringValue = state.url?.host() ?? ""
        domain.toolTip = state.url?.absoluteString
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !card.frame.contains(point) { onClose?() }
    }

    override func cancelOperation(_ sender: Any?) { onClose?() }

    @objc private func openClicked() { onOpenAsTab?() }
    @objc private func closeClicked() { onClose?() }

    func stopObserving() { stateTask?.cancel() }
}
