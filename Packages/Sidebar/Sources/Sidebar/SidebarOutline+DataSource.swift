import AppKit

// Data source: the outline's rows come from `rows`, folders show only their shown children.
extension SidebarOutline {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let entry = item as? SidebarEntry else { return rows.roots.count }
        return entry.shownChildren.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let entry = item as? SidebarEntry else { return rows.roots[index] }
        return entry.shownChildren[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? SidebarEntry)?.isFolder ?? false
    }
}
