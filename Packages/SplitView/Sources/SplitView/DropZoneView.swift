import AppKit
import AppShell
import BrowserCore

/// Covers the page while a sidebar tab is dragged: the left, right and bottom
/// edges are drop zones that split the page; the hovered one is highlighted.
@MainActor
final class DropZoneView: NSView {
    private(set) var hovered: SplitEdge? {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }
    var onDrop: ((SidebarItemID, SplitEdge) -> Void)?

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
        DropZones.edge(at: convert(info.draggingLocation, from: nil), in: bounds.size)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        hovered = edge(for: sender)
        return hovered == nil ? [] : .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { hovered = nil }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { hovered = nil }
        guard let edge = edge(for: sender),
              let raw = sender.draggingPasteboard.string(forType: SidebarDrag.pasteboardType) else { return false }
        onDrop?(SidebarItemID(raw), edge)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Faint hints for every zone, a stronger fill where the drop would go.
        for edge in [SplitEdge.left, .right, .bottom] {
            let rect = DropZones.rect(for: edge, in: bounds.size).insetBy(dx: 6, dy: 6)
            let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
            let active = edge == hovered
            NSColor.controlAccentColor.withAlphaComponent(active ? 0.22 : 0).setFill()
            path.fill()
            if active {
                NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
                path.lineWidth = 2
                path.stroke()
            }
        }
    }
}
