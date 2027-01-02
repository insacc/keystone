import AppKit
import AppShell
import BrowserCore

// Drag and drop: reorder, pin/unpin by crossing the divider, into and out of
// folders, and links dropped from outside.
extension SidebarOutline {
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let entry = item as? SidebarEntry, let sidebarItem = entry.item else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(sidebarItem.id.rawValue, forType: .sidebarItem)
        if let url = sidebarItem.currentURL ?? sidebarItem.pinnedURL {
            pasteboardItem.setString(url, forType: .URL)
            pasteboardItem.setString(url, forType: .string)
        }
        return pasteboardItem
    }

    // Other features (Split View's page drop zones) follow sidebar drags.
    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        let id = (draggedItems.first as? SidebarEntry)?.itemID?.rawValue
        isDragSourceActive = true
        NotificationCenter.default.post(name: SidebarDrag.began, object: id)
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragSourceActive = false
        NotificationCenter.default.post(name: SidebarDrag.ended, object: nil)
        dragDidEnd()
    }

    /// Runs after AppKit has finished the drag and removed its drop gap.
    func dragDidEnd() {
        guard !isDragInProgress else { return }
        Task { @MainActor [weak self] in self?.flushDeferredRowChanges() }
    }

    private func flushDeferredRowChanges() {
        // A new drag may have started before this turn.
        guard !isDragInProgress else { return }
        if let contents = pendingContents {
            pendingContents = nil
            apply(contents)
        }
        let folders = pendingDropExpansions
        pendingDropExpansions = []
        for id in folders {
            guard let folder = rows.entry(for: id), folder.isFolder,
                  outlineView.row(forItem: folder) >= 0 else { continue }
            // Before `isItemExpanded`, which reports these folders as collapsed.
            if folder.showsOpenTabsOnly {
                setFolderCollapsed(folder, false)
            } else if !outlineView.isItemExpanded(folder) {
                outlineView.animator().expandItem(folder)
            }
        }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        let dragged = draggedEntry(info)
        if dragged == nil, droppedURL(info) == nil { return [] }
        var parent = item as? SidebarEntry
        var childIndex = index
        if let target = parent, !target.isFolder || target.itemID == nil {
            (parent, childIndex) = retarget(target, index: index)
            outlineView.setDropItem(parent, dropChildIndex: childIndex)
        }
        guard DropResolver.destination(rows: rows, parent: parent, index: childIndex, dragged: dragged) != nil
        else { return [] }
        return dragged == nil ? .copy : .move
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        let parent = item as? SidebarEntry
        let dragged = draggedEntry(info)
        guard let destination = DropResolver.destination(rows: rows, parent: parent, index: index, dragged: dragged)
        else { return false }
        if let dragged, let original = dragged.item {
            animateLocalMove(dragged, to: parent, index: index)
            Task { await actions.move(original, to: destination) }
        } else if let url = droppedURL(info) {
            let session = windowSession
            guard let space = session.activeSpaceID else { return false }
            Task { await actions.openDropped(url, at: destination, space: space, in: session) }
        }
        return true
    }

    /// Drops onto a tab or the divider become drops between rows.
    private func retarget(_ target: SidebarEntry, index: Int) -> (SidebarEntry?, Int) {
        switch target.key {
        case .divider:
            return (nil, rows.pinnedCount)
        case .newTab:
            return (nil, rows.pinnedCount + 2)
        case .item:
            let parent = rows.parent(of: target)
            let siblings = parent?.shownChildren ?? rows.roots
            let position = siblings.firstIndex { $0 === target } ?? siblings.count
            return (parent, index < 0 ? position : index)
        }
    }

    private func animateLocalMove(_ entry: SidebarEntry, to parent: SidebarEntry?, index: Int) {
        // `rows.move` indexes full child lists, not the rows of a folder showing only some
        // of them. Those moves appear when the store write arrives.
        let involvesHiddenRows = [rows.parent(of: entry), parent].contains { $0?.showsOpenTabsOnly == true }
        if !involvesHiddenRows {
            guard let move = rows.move(entry, toParent: parent, index: index) else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.1, 0.4, 1)
                outlineView.moveItem(at: move.fromIndex, inParent: move.fromParent, to: move.toIndex, inParent: parent)
            }
        }
        // Expanding changes rows, which must wait until AppKit has removed the drop gap.
        guard let parent, let parentID = parent.itemID else { return }
        pendingDropExpansions.append(parentID)
        // A drop delivered outside a drag session (tests) has nothing to wait for.
        dragDidEnd()
    }

    func draggedEntry(_ info: any NSDraggingInfo) -> SidebarEntry? {
        guard let raw = info.draggingPasteboard.string(forType: .sidebarItem) else { return nil }
        return rows.entry(for: SidebarItemID(raw))
    }

    private func droppedURL(_ info: any NSDraggingInfo) -> URL? {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
        return urls?.first { ["http", "https", "file"].contains($0.scheme ?? "") }
    }
}

/// The right-click menu for a row (or the empty area).
@MainActor
final class SidebarMenuBuilder: NSObject, NSMenuDelegate {
    weak var outline: SidebarOutline?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let outline else { return }
        let row = outline.outlineView.clickedRow
        fill(menu, for: row >= 0 ? outline.outlineView.item(atRow: row) as? SidebarEntry : nil)
    }

    /// Adds the entries for a row, or for the empty area when `entry` is nil.
    func fill(_ menu: NSMenu, for entry: SidebarEntry?) {
        guard let outline else { return }
        guard let entry, let item = entry.item else {
            addGeneralItems(menu, outline)
            return
        }
        switch item.kind {
        case .folder: addFolderItems(menu, outline, entry, item)
        case .split, .note: addSplitItems(menu, outline, entry, item)  // no URL: pin, rename, move, close
        default: addTabItems(menu, outline, entry, item)
        }
        // Other features' entries go above the closing separator and "Close".
        let extra = outline.menuRegistry?.items(for: item) ?? []
        guard !extra.isEmpty else { return }
        let anchor = menu.items.lastIndex(where: \.isSeparatorItem) ?? menu.items.count
        menu.insertItem(.separator(), at: anchor)
        for (offset, entry) in extra.enumerated() {
            menu.insertItem(ClosureMenuItem(title: entry.title) { entry.action() }, at: anchor + 1 + offset)
        }
    }

    private func addSplitItems(_ menu: NSMenu, _ outline: SidebarOutline, _ entry: SidebarEntry, _ item: SidebarItem) {
        let actions = outline.actions
        menu.addItem(ClosureMenuItem(title: item.section == .pinned ? "Unpin" : "Pin") {
            Task { await actions.togglePinned(item) }
        })
        menu.addItem(ClosureMenuItem(title: "Rename") { outline.beginRename(entry) })
        if item.kind == .split {
            let paneIDs = entry.panes.map(\.id)
            let audio = TabAudio(paneIDs.compactMap { outline.tabs.tabStates[$0] })
            let hasLiveTab = paneIDs.contains { outline.tabs.liveTab(for: $0) != nil }
            menu.addItem(ClosureMenuItem(title: audio == .muted ? FavoriteMenuText.unmute : FavoriteMenuText.mute,
                                         enabled: hasLiveTab) {
                actions.setMuted(paneIDs, muted: audio != .muted)
            })
        }
        menu.addItem(moveToSpaceItem(outline, item))
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Close") { Task { await actions.close(item) } })
    }

    private func addGeneralItems(_ menu: NSMenu, _ outline: SidebarOutline) {
        menu.addItem(ClosureMenuItem(title: "New Tab") { outline.onNewTab?() })
        menu.addItem(ClosureMenuItem(title: "New Folder") {
            guard let space = outline.windowSession.activeSpaceID else { return }
            Task { await outline.actions.newFolder(in: space) }
        })
        guard !outline.tabs.isIncognito else { return }
        menu.addItem(ClosureMenuItem(title: LiveFolderText.newLiveFolder) { [weak outline] in
            outline?.liveFolders?.showNewFolderSheet()
        })
    }

    private func addFolderItems(_ menu: NSMenu, _ outline: SidebarOutline, _ entry: SidebarEntry, _ item: SidebarItem) {
        if let live = FolderPayload.decode(item).live {
            addLiveFolderItems(menu, outline, entry, item, live)
            return
        }
        let actions = outline.actions
        menu.addItem(ClosureMenuItem(title: "New Folder Inside") {
            Task { await actions.newFolder(in: item.spaceID, parent: item.id) }
        })
        menu.addItem(ClosureMenuItem(title: "Rename") { outline.beginRename(entry) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Delete Folder") { Task { await actions.close(item) } })
    }

    /// No "New Folder Inside": the source decides what the folder holds.
    private func addLiveFolderItems(_ menu: NSMenu, _ outline: SidebarOutline, _ entry: SidebarEntry, _ item: SidebarItem,
                                    _ live: LiveFolderPayload) {
        // Without an action, so the menu keeps it disabled.
        let status = NSMenuItem(title: live.statusText(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(ClosureMenuItem(title: LiveFolderText.refresh) { [weak outline] in
            Task { await outline?.liveFolders?.refresh(item.id) }
        })
        menu.addItem(ClosureMenuItem(title: LiveFolderText.rename) { outline.beginRename(entry) })
        menu.addItem(.separator())
        let actions = outline.actions
        menu.addItem(ClosureMenuItem(title: LiveFolderText.deleteFolder) { Task { await actions.close(item) } })
    }

    private func addTabItems(_ menu: NSMenu, _ outline: SidebarOutline, _ entry: SidebarEntry, _ item: SidebarItem) {
        let actions = outline.actions
        let url = outline.tabs.tabStates[item.id]?.url?.absoluteString ?? item.currentURL ?? item.pinnedURL
        menu.addItem(ClosureMenuItem(title: item.section == .pinned ? "Unpin" : "Pin") {
            Task { await actions.togglePinned(item) }
        })
        if !outline.tabs.isIncognito {
            menu.addItem(ClosureMenuItem(title: "Add to Favorites") { Task { await actions.moveToFavorites(item) } })
        }
        menu.addItem(ClosureMenuItem(title: "Rename") { outline.beginRename(entry) })
        menu.addItem(ClosureMenuItem(title: "Duplicate") { Task { await actions.duplicate(item) } })
        menu.addItem(ClosureMenuItem(title: "Copy URL", enabled: url != nil) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url ?? "", forType: .string)
        })
        let isMuted = outline.tabs.tabStates[item.id]?.isMuted == true
        menu.addItem(ClosureMenuItem(title: isMuted ? FavoriteMenuText.unmute : FavoriteMenuText.mute,
                                     enabled: outline.tabs.liveTab(for: item.id) != nil) {
            actions.toggleMute(item.id)
        })
        if item.section == .pinned, item.pinnedURL != nil, url != item.pinnedURL {
            menu.addItem(ClosureMenuItem(title: "Reset to Pinned URL") { Task { await actions.resetToPinnedURL(item) } })
        }
        menu.addItem(moveToSpaceItem(outline, item))
        if outline.rows.parent(of: entry)?.isLiveFolder == true {
            menu.addItem(ClosureMenuItem(title: LiveFolderText.removeFromFolder) { [weak outline] in
                Task { await outline?.liveFolders?.remove(item) }
            })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Close") { Task { await actions.close(item) } })
    }

    private func moveToSpaceItem(_ outline: SidebarOutline, _ item: SidebarItem) -> NSMenuItem {
        let holder = NSMenuItem(title: "Move to Space", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for space in outline.tabs.spaces where space.id != item.spaceID {
            submenu.addItem(ClosureMenuItem(title: space.name) {
                guard !outline.tabs.moveChangesProfile(item.id, to: space.id)
                        || Self.confirmProfileChange(to: space.name) else { return }
                Task { await outline.actions.moveToSpace(item, space.id) }
            })
        }
        holder.submenu = submenu
        holder.isEnabled = !submenu.items.isEmpty
        return holder
    }

    /// The target space uses another profile: the page reloads there, possibly signed out.
    static func confirmProfileChange(to space: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Move to \u{201C}\(space)\u{201D}?"
        alert.informativeText = "That space uses a different profile. The page will reload there and you may be signed out."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
