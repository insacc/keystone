import AppKit
import AppShell
import BrowserCore

// Folders: expanding, collapsing, and keeping open tabs visible in collapsed ones.
extension SidebarOutline {
    /// Tabs opened and not closed since (unloaded ones included), plus the active item.
    var openItems: Set<SidebarItemID> {
        var items = Set(tabs.tabStates.keys)
        if let active = windowSession.activeItemID { items.insert(active) }
        return items
    }

    func reloadRows() {
        // A reload keeps the selected row number, which may now be another item.
        let selected = outlineView.item(atRow: outlineView.selectedRow)
        outlineView.reloadData()
        applyExpansion(rows.roots)
        guard let selected else { return }
        let row = outlineView.row(forItem: selected)
        outlineView.selectRowIndexes(row >= 0 ? [row] : [], byExtendingSelection: false)
    }

    /// Makes the outline's native expansion match the model.
    func applyExpansion(_ entries: [SidebarEntry]) {
        isApplyingExpansion = true
        defer { isApplyingExpansion = false }
        func walk(_ entries: [SidebarEntry]) {
            for entry in entries where entry.isFolder {
                if !entry.isCollapsed || entry.showsOpenTabsOnly {
                    outlineView.expandItem(entry)
                    walk(entry.shownChildren)
                } else {
                    outlineView.collapseItem(entry)
                }
            }
        }
        walk(entries)
    }

    /// A click on a folder row.
    func toggleFolder(_ entry: SidebarEntry) {
        if entry.showsOpenTabsOnly {
            setFolderCollapsed(entry, false)
        } else if !outlineView.isItemExpanded(entry) {
            outlineView.animator().expandItem(entry)
        } else if entry.containsOpenItem {
            setFolderCollapsed(entry, true)
        } else {
            outlineView.animator().collapseItem(entry)
        }
    }

    /// Expanding by arrow key or accessibility. Folders that are natively collapsed are
    /// left to the outline.
    func showAllTabs(in entry: SidebarEntry, includingNested: Bool) {
        if entry.showsOpenTabsOnly { setFolderCollapsed(entry, false) }
        guard includingNested else { return }
        for child in entry.children where child.isFolder { showAllTabs(in: child, includingNested: true) }
    }

    /// Collapses a folder down to its open tabs, or shows the rest again. The item
    /// stays natively expanded; only its rows change.
    func setFolderCollapsed(_ entry: SidebarEntry, _ collapsed: Bool) {
        let shownBefore = entry.shownChildren
        let changedFolders = rows.setCollapsed(entry, collapsed)
        let changesOtherFolders = changedFolders.contains { $0 !== entry }
            || entry.children.contains { $0.isFolder && $0.containsOpenItem }
        if changesOtherFolders {
            reloadRows()
        } else {
            animateShownChildren(of: entry, from: shownBefore)
        }
        persist(changedFolders, collapsed: collapsed)
    }

    private func animateShownChildren(of entry: SidebarEntry, from shownBefore: [SidebarEntry]) {
        let shownAfter = entry.shownChildren
        let removed = IndexSet(shownBefore.indices.filter { !shownAfter.contains(shownBefore[$0]) })
        let inserted = IndexSet(shownAfter.indices.filter { !shownBefore.contains(shownAfter[$0]) })
        outlineView.beginUpdates()
        outlineView.removeItems(at: removed, inParent: entry, withAnimation: [.effectFade, .slideUp])
        outlineView.insertItems(at: inserted, inParent: entry, withAnimation: [.effectFade, .slideDown])
        outlineView.endUpdates()
        // Folders inserted just now start natively collapsed.
        applyExpansion([entry])
    }

    /// Saves in order: a quick collapse and expand must not end up stored the other way round.
    private func persist(_ folders: [SidebarEntry], collapsed: Bool) {
        let items = folders.compactMap(\.item)
        guard !items.isEmpty else { return }
        folderSave = Task { [actions, previous = folderSave] in
            await previous?.value
            for folder in items { await actions.setCollapsed(folder, collapsed) }
        }
    }

    // MARK: Native expansion (clicks, arrow keys, hovering with a drag)

    /// A native collapse would hide open tabs too, so those folders collapse our way.
    /// Returns whether it did. Not done in `shouldCollapseItem`: accessibility calls that
    /// just to ask whether a row can collapse.
    func collapseKeepingOpenTabs(_ entry: SidebarEntry) -> Bool {
        guard !isApplyingExpansion, entry.containsOpenItem else { return false }
        if !entry.showsOpenTabsOnly { setFolderCollapsed(entry, true) }
        return true
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        nativeExpansionChanged(notification, collapsed: false)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        nativeExpansionChanged(notification, collapsed: true)
    }

    private func nativeExpansionChanged(_ notification: Notification, collapsed: Bool) {
        guard !isApplyingExpansion,
              let entry = notification.userInfo?["NSObject"] as? SidebarEntry else { return }
        persist(rows.setCollapsed(entry, collapsed), collapsed: collapsed)
        if !collapsed { applyExpansion(entry.shownChildren) }
    }
}
