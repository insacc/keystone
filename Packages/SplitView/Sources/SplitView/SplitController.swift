import AppShell
import BrowserCore
import Foundation

/// Splits: sidebar items of kind `.split` whose child tabs show side by side.
@MainActor
final class SplitController {
    let tabs: TabManager
    var store: BrowserStore { tabs.store }

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    // MARK: Reading

    /// The split holding an item (from the active space's contents).
    func split(containing id: SidebarItemID) -> SidebarItem? {
        let items = tabs.contents.flattened
        guard let item = items.first(where: { $0.id == id }), let parent = item.parentID,
              let split = items.first(where: { $0.id == parent }), split.kind == .split else { return nil }
        return split
    }

    /// A split's tabs, in order.
    func panes(of split: SidebarItemID) -> [SidebarItem] {
        tabs.contents.flattened.filter { $0.parentID == split }.sorted { $0.sortKey < $1.sortKey }
    }

    /// TabManager.pageGroup: a pane brings its siblings on screen.
    func pageGroup(_ id: SidebarItemID) -> [SidebarItemID] {
        guard let split = split(containing: id) else { return [id] }
        return panes(of: split.id).map(\.id)
    }

    func layout(of split: SidebarItem) -> SplitLayout { SplitLayout.decode(split.payload) }

    // MARK: Making and changing splits

    /// Splits `target` with `dropped`: a new split at `target`'s place, `dropped`
    /// on the given edge. If `target` is already in a split, `dropped` joins it.
    /// Returns the split's id.
    @discardableResult
    func drop(_ dropped: SidebarItemID, on target: SidebarItemID, edge: SplitEdge) async -> SidebarItemID? {
        guard dropped != target else { return nil }
        await store.flush()
        guard let targetItem = try? await store.item(target), let droppedItem = try? await store.item(dropped),
              targetItem.kind == .tab, droppedItem.kind == .tab else { return nil }
        if let existing = targetItem.parentID, let parent = try? await store.item(existing), parent.kind == .split {
            return await addPane(dropped, to: parent, edge: edge) ? parent.id : nil
        }
        // A tab that was in another split leaves it first.
        let leftSplit = await splitParent(of: droppedItem)
        let layout = SplitLayout(orientation: SplitLayout.orientation(for: edge), ratios: [0.5, 0.5])
        do {
            let split = try await store.insertItem(
                SidebarItem(spaceID: targetItem.spaceID, parentID: targetItem.parentID, kind: .split,
                            section: targetItem.section, sortKey: "", createdAt: Date(), payload: layout.payload),
                placement: .before(target))
            let order = edge.isLeading ? [dropped, target] : [target, dropped]
            for id in order {
                try await store.moveItem(id, to: targetItem.spaceID, section: targetItem.section, parent: split.id,
                                         placement: .bottom)
            }
            if let leftSplit { await unwrapIfNeeded(leftSplit) }
            await settle(split.id, count: 2)
            await tabs.activate(dropped)
            tabs.refreshPageGroup()
            return split.id
        } catch {
            NSLog("SplitView: cannot split: \(error)")
            return nil
        }
    }

    /// The active tab was dragged onto its own page: it takes `edge`, the most
    /// recent other tab takes the rest, and the dragged tab keeps focus.
    func dropActive(_ active: SidebarItemID, edge: SplitEdge) async {
        guard let recent = mostRecentTab(besides: active),
              await drop(recent.id, on: active, edge: edge.opposite) != nil else { return }
        await tabs.activate(active)
    }

    /// Adds a tab to a split (at most four panes). Ratios reset to equal shares.
    @discardableResult
    func addPane(_ id: SidebarItemID, to split: SidebarItem, edge: SplitEdge) async -> Bool {
        let current = ((try? await store.items(in: split.spaceID)) ?? []).filter { $0.parentID == split.id }
            .sorted { $0.sortKey < $1.sortKey }
        guard current.count < SplitLayout.maxPanes, !current.contains(where: { $0.id == id }),
              let item = try? await store.item(id), item.kind == .tab else { return false }
        let leftSplit = await splitParent(of: item)
        let placement: Placement<SidebarItemID> = edge.isLeading ? current.first.map { .before($0.id) } ?? .bottom : .bottom
        do {
            try await store.moveItem(id, to: split.spaceID, section: split.section, parent: split.id, placement: placement)
            var layout = layout(of: split)
            layout.ratios = []
            try await store.setPayload(split.id, layout.payload)
        } catch {
            NSLog("SplitView: cannot add pane: \(error)")
            return false
        }
        if let leftSplit { await unwrapIfNeeded(leftSplit) }
        await settle(split.id, count: current.count + 1)
        await tabs.activate(id)
        tabs.refreshPageGroup()
        return true
    }

    /// Closes a pane: a Today tab goes to the archive, a pinned one moves out below
    /// the split and unloads. One tab left becomes a normal tab. Focus stays in the split.
    func closePane(_ id: SidebarItemID) async {
        await store.flush()
        guard let item = try? await store.item(id), let split = await splitParent(of: item) else {
            await tabs.close(id)
            return
        }
        let current = panes(of: split.id).map(\.id)
        let remaining = current.filter { $0 != id }
        // Focus a sibling first, so TabManager does not pick a tab outside the split.
        if tabs.activeItemID == id, !remaining.isEmpty, let position = current.firstIndex(of: id) {
            await tabs.activate(remaining[min(position, remaining.count - 1)])
        }
        if split.section == .pinned {
            do {
                try await store.moveItem(id, to: split.spaceID, section: .pinned, parent: split.parentID,
                                         placement: .after(split.id))
            } catch {
                NSLog("SplitView: cannot close pane: \(error)")
                return
            }
            // Unload only once the pane has left the split, or the split loads it again.
            await settle(split.id, count: remaining.count)
            await tabs.close(id)
        } else {
            await tabs.archive(id, reason: .closed)
            await settle(split.id, count: remaining.count)
        }
        await unwrapIfNeeded(split)
        tabs.refreshPageGroup()
    }

    /// Breaks a split up into normal tabs at its place.
    func separate(_ splitID: SidebarItemID) async {
        await store.flush()
        guard let split = try? await store.item(splitID), split.kind == .split else { return }
        let focused = tabs.activeItemID
        let panes = ((try? await store.items(in: split.spaceID)) ?? []).filter { $0.parentID == splitID }
            .sorted { $0.sortKey < $1.sortKey }
        for pane in panes {
            try? await store.moveItem(pane.id, to: split.spaceID, section: split.section, parent: split.parentID,
                                      placement: .before(splitID))
        }
        try? await store.deleteItem(splitID)
        await waitFor { !tabs.contents.flattened.contains { $0.id == splitID } }
        tabs.refreshPageGroup()
        if let focused, panes.contains(where: { $0.id == focused }) { await tabs.activate(focused) }
    }

    /// A split with one tab left turns back into that tab; an empty one goes away.
    func unwrapIfNeeded(_ split: SidebarItem) async {
        let panes = ((try? await store.items(in: split.spaceID)) ?? []).filter { $0.parentID == split.id }
        if panes.count <= 1 { await separate(split.id) }
    }

    func setRatios(_ ratios: [Double], for splitID: SidebarItemID) async {
        guard let split = try? await store.item(splitID) else { return }
        var layout = layout(of: split)
        guard layout.ratios != ratios else { return }
        layout.ratios = ratios
        try? await store.setPayload(splitID, layout.payload)
    }

    func toggleOrientation(_ splitID: SidebarItemID) async {
        guard let split = try? await store.item(splitID) else { return }
        var layout = layout(of: split)
        layout.orientation = layout.orientation == .horizontal ? .vertical : .horizontal
        try? await store.setPayload(splitID, layout.payload)
    }

    /// ⇧⌘D: the active tab with the most recently used other tab (joining the
    /// active split if there is one).
    func splitWithRecent() async {
        guard let active = tabs.activeItemID, let recent = mostRecentTab(besides: active) else { return }
        await drop(recent.id, on: active, edge: .right)
    }

    /// The most recently used tab of the space that is not `id` and not in a split.
    func mostRecentTab(besides id: SidebarItemID) -> SidebarItem? {
        let inSplit = Set(tabs.contents.flattened.filter { $0.kind == .split }.map(\.id))
        let candidates = tabs.contents.flattened.filter {
            $0.kind == .tab && $0.id != id && !($0.parentID.map(inSplit.contains) ?? false)
        }
        return candidates.max { ($0.lastActiveAt ?? $0.createdAt) < ($1.lastActiveAt ?? $1.createdAt) }
    }

    // MARK: Helpers

    private func splitParent(of item: SidebarItem) async -> SidebarItem? {
        guard let parent = item.parentID, let split = try? await store.item(parent), split.kind == .split else { return nil }
        return split
    }

    /// Waits (up to a second) for TabManager's observed contents to show a change.
    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func settle(_ split: SidebarItemID, count: Int) async {
        await waitFor { panes(of: split).count == count }
    }
}
