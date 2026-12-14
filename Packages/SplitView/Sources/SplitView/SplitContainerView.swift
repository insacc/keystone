import AppKit
import BrowserCore
import DesignSystem
import EngineKit

/// One pane: a slim header (site and a close button shown on hover) above the
/// tab's page, on a rounded card; the focused pane is outlined.
@MainActor
final class SplitPaneView: NSView {
    static let headerHeight: CGFloat = 22
    let id: SidebarItemID
    private let header = NSTextField(labelWithString: "")
    private let close = NSButton()
    private let content = NSView()
    private var tracking: NSTrackingArea?
    var onClose: (() -> Void)?

    var isFocused = false {
        didSet { layer?.borderWidth = isFocused ? 2 : 0 }
    }

    init(id: SidebarItemID) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = Palette.contentBackground.cgColor
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        header.font = .systemFont(ofSize: 11, weight: .medium)
        header.textColor = .secondaryLabelColor
        header.lineBreakMode = .byTruncatingTail
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Pane")
        close.bezelStyle = .accessoryBarAction
        close.isBordered = false
        close.target = self
        close.action = #selector(closeClicked)
        close.alphaValue = 0
        close.toolTip = "Close Pane"
        content.wantsLayer = true
        for view in [header, close, content] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Layer colours are resolved once; re-resolve them when light/dark changes.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.contentBackground.cgColor
            layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let height = Self.headerHeight
        header.frame = NSRect(x: 10, y: 4, width: bounds.width - 40, height: height - 6)
        close.frame = NSRect(x: bounds.width - 26, y: 2, width: 20, height: height - 4)
        content.frame = NSRect(x: 0, y: height, width: bounds.width, height: max(bounds.height - height, 0))
        content.subviews.first?.frame = content.bounds
    }

    /// Hosts the tab's view (moving it here if the page area held it).
    func host(_ view: NSView, title: String) {
        header.stringValue = title
        setAccessibilityLabel(title)
        guard view.superview !== content else { return }
        content.subviews.forEach { $0.removeFromSuperview() }
        view.removeFromSuperview()
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { close.animator().alphaValue = 1 }
    override func mouseExited(with event: NSEvent) { close.animator().alphaValue = 0 }

    @objc private func closeClicked() { onClose?() }
}

/// A split's panes with draggable dividers (NSSplitView), each at least 280 pt.
@MainActor
final class SplitContainerView: NSView, NSSplitViewDelegate {
    let splitID: SidebarItemID
    private let splitView = NSSplitView()
    private(set) var panes: [SplitPaneView] = []
    private var ratios: [Double] = []
    private var applyingRatios = false
    var onRatiosChanged: (([Double]) -> Void)?
    var onClosePane: ((SidebarItemID) -> Void)?

    init(splitID: SidebarItemID) {
        self.splitID = splitID
        super.init(frame: .zero)
        splitView.dividerStyle = .thin
        splitView.delegate = self
        splitView.autoresizingMask = [.width, .height]
        addSubview(splitView)
        setAccessibilityIdentifier("split-view")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var paneIDs: [SidebarItemID] { panes.map(\.id) }

    /// What one pane shows.
    struct Entry {
        var id: SidebarItemID
        var view: NSView
        var title: String
    }

    /// Shows `entries` in order.
    func update(entries: [Entry], layout: SplitLayout, focused: SidebarItemID?) {
        splitView.isVertical = layout.orientation == .horizontal
        if entries.map(\.id) != paneIDs {
            panes.forEach { $0.removeFromSuperview() }
            panes = entries.map { entry in
                let pane = SplitPaneView(id: entry.id)
                pane.onClose = { [weak self] in self?.onClosePane?(entry.id) }
                return pane
            }
            panes.forEach(splitView.addArrangedSubview)
            ratios = []
        }
        for (pane, entry) in zip(panes, entries) {
            pane.host(entry.view, title: entry.title)
            pane.isFocused = entry.id == focused && panes.count > 1
        }
        let wanted = layout.ratios(for: panes.count)
        if wanted != ratios {
            ratios = wanted
            applyRatios()
        }
    }

    override func layout() {
        super.layout()
        splitView.frame = bounds
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        splitView.frame = bounds
        applyRatios()
    }

    private var totalLength: CGFloat {
        let length = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        return length - splitView.dividerThickness * CGFloat(max(panes.count - 1, 0))
    }

    private func applyRatios() {
        guard panes.count > 1, totalLength > 0 else { return }
        applyingRatios = true
        defer { applyingRatios = false }
        let lengths = SplitLayout.lengths(ratios, total: totalLength)
        var position: CGFloat = 0
        for index in 0..<(lengths.count - 1) {
            position += lengths[index]
            splitView.setPosition(position, ofDividerAt: index)
            position += splitView.dividerThickness
        }
    }

    // MARK: NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        let before = panes[dividerIndex].frame
        let start = splitView.isVertical ? before.minX : before.minY
        return max(proposedMinimumPosition, start + SplitLayout.minPaneLength)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        let after = panes[dividerIndex + 1].frame
        let end = splitView.isVertical ? after.maxX : after.maxY
        return min(proposedMaximumPosition, end - SplitLayout.minPaneLength)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !applyingRatios, notification.userInfo?["NSSplitViewDividerIndex"] != nil else { return }
        let lengths = panes.map { splitView.isVertical ? $0.frame.width : $0.frame.height }
        ratios = SplitLayout.ratios(from: lengths)
        onRatiosChanged?(ratios)
    }
}
