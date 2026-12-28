import AppKit
import AppShell
import BrowserCore
import DesignSystem

/// Covers the page while a sidebar tab is dragged. Every point is in a drop zone
/// that splits the page; the place the new pane will take is highlighted.
@MainActor
final class DropZoneView: NSView {
    private(set) var hovered: SplitEdge? {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }
    var onDrop: ((SidebarItemID, SplitEdge) -> Void)?
    /// Called when the drag session that reached these zones ends, dropped or not.
    var onDragEnded: (() -> Void)?
    /// False when the dragged tab cannot split the page: the view still covers it,
    /// so the page does not load the dragged tab's URL.
    var acceptsDrops = true {
        didSet { needsDisplay = true }
    }

    /// The existing split's direction (only its two ends take drops); nil for a new split.
    var axis: SplitLayout.Orientation?
    /// The part of the page the new pane will take.
    var share: CGFloat = 0.5

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([SidebarDrag.pasteboardType])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Split View drop zones")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private func edge(for info: any NSDraggingInfo) -> SplitEdge? {
        guard acceptsDrops else { return nil }
        return DropZones.edge(at: convert(info.draggingLocation, from: nil), in: bounds.size, axis: axis)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        hovered = edge(for: sender)
        return hovered == nil ? [] : .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { hovered = nil }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        hovered = nil
        onDragEnded?()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { hovered = nil }
        guard let edge = edge(for: sender),
              let raw = sender.draggingPasteboard.string(forType: SidebarDrag.pasteboardType) else { return false }
        onDrop?(SidebarItemID(raw), edge)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Never fully transparent: macOS passes drags through clear window areas.
        NSColor.controlAccentColor.withAlphaComponent(acceptsDrops ? 0.08 : 0.02).setFill()
        bounds.fill()
        guard let hovered else { return }
        let rect = DropZones.rect(for: hovered, in: bounds.size, share: share).insetBy(dx: 6, dy: 6)
        let path = NSBezierPath(roundedRect: rect, xRadius: CornerRadius.card, yRadius: CornerRadius.card)
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}
