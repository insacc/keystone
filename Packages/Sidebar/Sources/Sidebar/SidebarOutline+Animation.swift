import AppKit

// Animating rows that appear and disappear (a tab closed or opened) instead of reloading.
extension SidebarOutline {
    /// Row animations last a touch longer than hover so the slide reads as motion.
    static let rowAnimationDuration: TimeInterval = 0.2

    /// Removes and inserts rows in place, so the rows around them slide instead of jumping.
    func animateRowChanges(_ changes: SidebarRows.RowChanges) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let removal: NSTableView.AnimationOptions = reduceMotion ? .effectFade : [.effectFade, .slideUp]
        let insertion: NSTableView.AnimationOptions = reduceMotion ? .effectFade : [.effectFade, .slideDown]
        let selected = outlineView.item(atRow: outlineView.selectedRow)
        if !changes.isEmpty {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.rowAnimationDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                outlineView.beginUpdates()
                for change in changes.removals {
                    outlineView.removeItems(at: change.indexes, inParent: change.parent, withAnimation: removal)
                }
                for change in changes.insertions {
                    outlineView.insertItems(at: change.indexes, inParent: change.parent, withAnimation: insertion)
                }
                outlineView.endUpdates()
            } completionHandler: { [weak self] in
                // A different row now sits under a pointer that did not move.
                MainActor.assumeIsolated { self?.outlineView.reportPointer() }
            }
        }
        // The outline caches the children of collapsed folders; refresh the ones that changed.
        // One inside another collapsed folder has no row, so its nearest ancestor with a
        // row reloads instead (that ancestor is collapsed, so nothing visible reloads).
        let stale = rows.foldersToReload(changes.hiddenChangedFolders) { outlineView.row(forItem: $0) >= 0 }
        for folder in stale {
            outlineView.reloadItem(folder, reloadChildren: true)
        }
        // Folders inserted just now start natively collapsed.
        applyExpansion(changes.insertedFolders)
        refreshVisibleRows()
        guard let selected else { return }
        let row = outlineView.row(forItem: selected)
        outlineView.selectRowIndexes(row >= 0 ? [row] : [], byExtendingSelection: false)
    }
}
