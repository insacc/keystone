import AppKit

// Hover: one highlighted row that follows the pointer, also while the list scrolls under it.
extension SidebarOutline {
    /// Recomputes hover as the list scrolls under a pointer that may not move.
    func followScrolling(of scrollView: NSScrollView) {
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(listDidScroll(_:)),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
    }

    @objc private func listDidScroll(_ notification: Notification) { outlineView.reportPointer() }

    /// A fast scroll reports its new position before the rows there have views.
    func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
        self.outlineView.reportPointer()
    }

    func updateHover(at point: NSPoint?) {
        let row = point.map { outlineView.row(at: $0) } ?? -1
        let rowView = row >= 0
            ? outlineView.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView : nil
        guard rowView !== hoveredRowView else { return }
        hoveredRowView?.setHovered(false)
        hoveredRowView = rowView
        rowView?.setHovered(true)
    }
}
