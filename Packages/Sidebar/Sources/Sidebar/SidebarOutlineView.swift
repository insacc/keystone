import AppKit

/// Outline view that keeps clicks on accessory buttons from starting drags, reports
/// the pointer's position for row hover, and treats folders showing only their open
/// tabs as collapsed.
@MainActor
final class SidebarOutlineView: NSOutlineView {
    /// The pointer's position in the list, or nil when it is outside the visible rows.
    var onPointerChange: ((NSPoint?) -> Void)?

    /// Whether a folder shows only its open tabs. It is natively expanded then, but
    /// arrow keys and accessibility must treat it as collapsed.
    var showsOpenTabsOnly: ((Any) -> Bool)?
    /// Called before an item expands: the item, and whether everything inside expands too.
    var onExpand: ((Any, Bool) -> Void)?
    /// Called before an item collapses. Returns true if that replaced the native collapse.
    var onCollapse: ((Any) -> Bool)?

    /// True from the moment a drag enters the list until it leaves or ends.
    private(set) var isDropTargeted = false
    /// Called once a drag over the list has left it or ended.
    var onDropTargetEnded: (() -> Void)?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isDropTargeted = true
        return super.draggingEntered(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        endDropTargeting()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        // NSOutlineView does not implement this optional selector. Calling super raises an exception.
        endDropTargeting()
    }

    private func endDropTargeting() {
        guard isDropTargeted else { return }
        isDropTargeted = false
        onDropTargetEnded?()
    }

    /// Accessibility reads a row's expanded state from here.
    override func isItemExpanded(_ item: Any?) -> Bool {
        if let item, showsOpenTabsOnly?(item) == true { return false }
        return super.isItemExpanded(item)
    }

    override func expandItem(_ item: Any?, expandChildren: Bool) {
        // Hovering a drag over such a folder must not change rows mid-drag; a drop expands it afterwards.
        if isDropTargeted, let item, showsOpenTabsOnly?(item) == true { return }
        if let item { onExpand?(item, expandChildren) }
        super.expandItem(item, expandChildren: expandChildren)
    }

    override func collapseItem(_ item: Any?, collapseChildren: Bool) {
        if let item, onCollapse?(item) == true { return }
        super.collapseItem(item, collapseChildren: collapseChildren)
    }

    /// The outline ignores Right on an item that is already natively expanded.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard event.specialKey == .rightArrow, modifiers.isSubset(of: .option),
              let item = item(atRow: selectedRow), showsOpenTabsOnly?(item) == true else {
            super.keyDown(with: event)
            return
        }
        expandItem(item, expandChildren: modifiers == .option)
    }

    /// One area for the whole list. Per-row areas lose exit events while scrolling.
    private lazy var hoverArea = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !trackingAreas.contains(hoverArea) { addTrackingArea(hoverArea) }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        reportPointer()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        reportPointer()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        // Exits from subviews' areas can bubble up here; only the list's own counts.
        if event.trackingArea === hoverArea { onPointerChange?(nil) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportPointer()
    }

    /// Reports where the pointer is now, not where a queued event says it was.
    func reportPointer() {
        guard let window else {
            onPointerChange?(nil)
            return
        }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        onPointerChange?(visibleRect.contains(point) ? point : nil)
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        // Folders toggle on click; hide the disclosure triangle like Arc.
        .zero
    }

    /// Cells start at the row's edge plus their indentation: without the hidden
    /// triangle's gutter, icons line up with the Favorites and the address field.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        guard column == 0, row >= 0 else { return frame }
        let start = CGFloat(level(forRow: row)) * indentationPerLevel
        frame.size.width += frame.minX - start
        frame.origin.x = start
        return frame
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let field = responder as? NSTextField, field.isEditable { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }
}
