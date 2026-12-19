import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit

/// One pane: a slim header (site and a close button shown on hover) above the
/// tab's page, on its own rounded card; the focused pane is outlined.
@MainActor
final class SplitPaneView: NSView {
    static let headerHeight: CGFloat = 22
    let id: SidebarItemID
    private let header = NSTextField(labelWithString: "")
    private let close = ChromeButton(symbol: "xmark", label: "Close Pane")
    private let content = NSView()
    private var tracking: NSTrackingArea?
    var onClose: (() -> Void)?

    var isFocused = false {
        didSet { updateColors() }
    }

    init(id: SidebarItemID) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.applyCornerRadius(PageCard.cornerRadius)
        layer?.masksToBounds = true
        header.font = .systemFont(ofSize: 11, weight: .medium)
        header.textColor = .secondaryLabelColor
        header.lineBreakMode = .byTruncatingTail
        close.target = self
        close.action = #selector(closeClicked)
        close.alphaValue = 0
        content.wantsLayer = true
        for view in [header, close, content] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        updateColors()
    }

    /// Layer colours are resolved once; re-resolve them when light/dark changes.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// An accent outline on the focused pane, the page card's hairline on the others.
    private func updateColors() {
        layer?.borderWidth = isFocused ? 2 : 1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.contentBackground.cgColor
            layer?.borderColor = isFocused ? NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
                : PageCard.hairline(for: effectiveAppearance).cgColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let height = Self.headerHeight
        header.frame = NSRect(x: 10, y: 4, width: bounds.width - 40, height: height - 6)
        close.frame = NSRect(x: bounds.width - 26, y: (height - 20) / 2, width: 20, height: 20)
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

    override func mouseEntered(with event: NSEvent) { Interaction.animate { close.animator().alphaValue = 1 } }
    override func mouseExited(with event: NSEvent) { Interaction.animate { close.animator().alphaValue = 0 } }

    @objc private func closeClicked() { onClose?() }
}

/// Clear gaps between the panes' cards: the themed frame shows through, and the
/// whole gap drags.
@MainActor
private final class PaneSplitView: NSSplitView {
    override var dividerThickness: CGFloat { 8 }
    override var dividerColor: NSColor { .clear }

    /// True while panes are laid out by code rather than by a drag.
    private(set) var isArranging = false

    /// Runs a layout change that is not a drag. NSSplitView queues "divider moved" notices
    /// when panes are added and sends them on a later resize or layout pass. At launch they
    /// carry zero-size panes, which must not replace the saved ratios.
    func arrange(_ change: () -> Void) {
        let wasArranging = isArranging
        isArranging = true
        defer { isArranging = wasArranging }
        change()
    }

    override func layout() { arrange { super.layout() } }
    override func setFrameSize(_ newSize: NSSize) { arrange { super.setFrameSize(newSize) } }
    override func resizeSubviews(withOldSize oldSize: NSSize) { arrange { super.resizeSubviews(withOldSize: oldSize) } }
}

/// A split's panes with draggable gaps (NSSplitView), each at least 280 pt when
/// there is room for that.
@MainActor
final class SplitContainerView: NSView, NSSplitViewDelegate, DrawsOwnPageCards {
    let splitID: SidebarItemID
    private let splitView = PaneSplitView()
    private(set) var panes: [SplitPaneView] = []
    private var ratios: [Double] = []
    var onRatiosChanged: (([Double]) -> Void)?
    var onClosePane: ((SidebarItemID) -> Void)?

    init(splitID: SidebarItemID) {
        self.splitID = splitID
        super.init(frame: .zero)
        splitView.dividerStyle = .thin
        splitView.delegate = self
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
        let isVertical = layout.orientation == .horizontal
        let turned = splitView.isVertical != isVertical
        if turned { splitView.arrange { splitView.isVertical = isVertical } }
        if entries.map(\.id) != paneIDs {
            splitView.arrange {
                panes.forEach { $0.removeFromSuperview() }
                panes = entries.map { entry in
                    let pane = SplitPaneView(id: entry.id)
                    pane.onClose = { [weak self] in self?.onClosePane?(entry.id) }
                    return pane
                }
                panes.forEach(splitView.addArrangedSubview)
            }
            ratios = []
        }
        for (pane, entry) in zip(panes, entries) {
            pane.host(entry.view, title: entry.title)
            pane.isFocused = entry.id == focused && panes.count > 1
        }
        let wanted = layout.ratios(for: panes.count)
        if wanted != ratios || turned {
            ratios = wanted
            applyRatios()
        }
    }

    override func layout() {
        super.layout()
        resizeSplitView()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resizeSplitView()
    }

    private func resizeSplitView() {
        guard splitView.frame != bounds else { return }
        splitView.frame = bounds
        applyRatios()
    }

    private var totalLength: CGFloat {
        let length = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        return length - splitView.dividerThickness * CGFloat(max(panes.count - 1, 0))
    }

    /// Places every pane from the ratios. Frames are set directly: moving dividers one by one
    /// depends on where the panes were, and goes wrong when they start out without a size.
    private func applyRatios() {
        guard ratios.count == panes.count else { return }
        let size = splitView.bounds.size
        let lengths = SplitLayout.lengths(ratios, total: max(totalLength, 0))
        splitView.arrange {
            var position: CGFloat = 0
            for (index, pane) in panes.enumerated() {
                let start = position.rounded()
                position += lengths[index]
                let length = position.rounded() - start
                pane.frame = splitView.isVertical ? NSRect(x: start, y: 0, width: length, height: size.height)
                    : NSRect(x: 0, y: start, width: size.width, height: length)
                position += splitView.dividerThickness
            }
            // The dividers' drag areas follow the panes.
            splitView.needsDisplay = true
            splitView.window?.invalidateCursorRects(for: splitView)
        }
    }

    private func isBetweenPanes(dividerAt index: Int) -> Bool {
        panes.indices.contains(index) && panes.indices.contains(index + 1)
    }

    /// Where a drag may put a divider's leading edge: both neighbours keep the minimum.
    /// Without room to move (a point or less is only rounding), it stays where it is.
    /// Nil when the divider is not between two panes: AppKit has asked about one after the
    /// last pane on a mouse-down, and trusting its index crashed the app.
    private func dragRange(ofDividerAt index: Int) -> ClosedRange<CGFloat>? {
        guard isBetweenPanes(dividerAt: index) else { return nil }
        let before = panes[index].frame
        let after = panes[index + 1].frame
        let (start, current, end) = splitView.isVertical
            ? (before.minX, before.maxX, after.maxX) : (before.minY, before.maxY, after.maxY)
        let minimum = SplitLayout.minimumLength(total: totalLength, count: panes.count)
        let lower = start + minimum
        let upper = end - splitView.dividerThickness - minimum
        return upper - lower > 1 ? lower...upper : current...current
    }

    // MARK: NSSplitViewDelegate

    /// Every resize keeps the ratios (AppKit's own rule would drift from them).
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        applyRatios()
    }

    // While we arrange the panes their frames are stale, and `SplitLayout.lengths`
    // already keeps the minimum: only the user's drags are constrained here.

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard !self.splitView.isArranging, let range = dragRange(ofDividerAt: dividerIndex) else {
            return proposedMinimumPosition
        }
        return max(proposedMinimumPosition, range.lowerBound)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard !self.splitView.isArranging, let range = dragRange(ofDividerAt: dividerIndex) else {
            return proposedMaximumPosition
        }
        return min(proposedMaximumPosition, range.upperBound)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !splitView.isArranging,
              let dividerIndex = notification.userInfo?["NSSplitViewDividerIndex"] as? Int else { return }
        // Not a gap between two panes: put them back rather than save what it did to them.
        guard isBetweenPanes(dividerAt: dividerIndex) else {
            applyRatios()
            return
        }
        let lengths = panes.map { splitView.isVertical ? $0.frame.width : $0.frame.height }
        ratios = SplitLayout.ratios(from: lengths)
        onRatiosChanged?(ratios)
    }
}
