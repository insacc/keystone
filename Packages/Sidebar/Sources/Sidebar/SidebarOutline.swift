import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import UniformTypeIdentifiers

extension NSPasteboard.PasteboardType {
    /// A sidebar item id being dragged inside Keystone.
    static let sidebarItem = SidebarDrag.pasteboardType
}

/// Pinned and Today as one NSOutlineView: nested folders, drag and drop with
/// animated gaps, rename, context menu.
@MainActor
final class SidebarOutline: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
    let outlineView = SidebarOutlineView()
    let rows = SidebarRows()
    let actions: SidebarActions
    var tabs: TabManager { actions.tabs }
    /// Opens the address field for a new tab.
    var onNewTab: (() -> Void)?
    /// Context-menu entries from other features.
    var menuRegistry: SidebarItemMenuRegistry?
    /// Set while the outline is made to match the model, so that is not taken for a click.
    var isApplyingExpansion = false
    /// The latest save of folders' collapsed state. The next one waits for it.
    var folderSave: Task<Void, Never>?
    private var titleBeforeRename: String?
    /// Arc's tab row height.
    static let rowHeight: CGFloat = 32

    init(actions: SidebarActions) {
        self.actions = actions
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.rowHeight = Self.rowHeight
        outlineView.indentationPerLevel = 14
        outlineView.backgroundColor = .clear
        outlineView.style = .plain
        outlineView.selectionHighlightStyle = .none
        outlineView.intercellSpacing = NSSize(width: 0, height: 2)
        outlineView.floatsGroupRows = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.doubleAction = #selector(rowDoubleClicked)
        outlineView.registerForDraggedTypes([.sidebarItem, .URL, .fileURL])
        outlineView.draggingDestinationFeedbackStyle = .gap
        outlineView.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        outlineView.setDraggingSourceOperationMask(.copy, forLocal: false)
        outlineView.menu = NSMenu()
        outlineView.menu?.delegate = menuBuilder
        menuBuilder.outline = self
        outlineView.setAccessibilityIdentifier("sidebar-outline")
        FaviconCache.shared.onLoad = { [weak self] in self?.refreshVisibleRows() }
        outlineView.showsOpenTabsOnly = { ($0 as? SidebarEntry)?.showsOpenTabsOnly ?? false }
        outlineView.onExpand = { [weak self] item, includingNested in
            guard let self, !isApplyingExpansion, let entry = item as? SidebarEntry else { return }
            showAllTabs(in: entry, includingNested: includingNested)
        }
        outlineView.onCollapse = { [weak self] item in
            guard let self, let entry = item as? SidebarEntry else { return false }
            return collapseKeepingOpenTabs(entry)
        }
        outlineView.onPointerChange = { [weak self] point in self?.updateHover(at: point) }
    }

    private let menuBuilder = SidebarMenuBuilder()

    // MARK: Hover

    /// The only row showing hover. Held by view, not index: rows move and reload.
    private weak var hoveredRowView: SidebarRowView?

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

    private func updateHover(at point: NSPoint?) {
        let row = point.map { outlineView.row(at: $0) } ?? -1
        let rowView = row >= 0
            ? outlineView.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView : nil
        guard rowView !== hoveredRowView else { return }
        hoveredRowView?.setHovered(false)
        hoveredRowView = rowView
        rowView?.setHovered(true)
    }

    // MARK: Updating from TabManager

    /// Applies new contents: a full reload when the structure or the open tabs shown in
    /// collapsed folders changed, otherwise a cell refresh.
    func apply(_ contents: SpaceContents) {
        if rows.update(contents, openItems: openItems) {
            reloadRows()
        } else {
            refreshVisibleRows()
        }
    }

    /// Re-renders visible rows (titles, favicons, active highlight) without reloading.
    func refreshVisibleRows() {
        let visible = outlineView.rows(in: outlineView.visibleRect)
        guard visible.length > 0 else { return }
        for row in visible.location..<NSMaxRange(visible) {
            guard let entry = outlineView.item(atRow: row) as? SidebarEntry else { continue }
            if let rowView = outlineView.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView {
                rowView.isActive = isActive(entry)
            }
            if let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ItemCellView {
                configure(cell, entry)
            }
        }
    }

    // MARK: Data source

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

    // MARK: Views

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = SidebarRowView()
        guard let entry = item as? SidebarEntry else { return rowView }
        rowView.isActive = isActive(entry)
        rowView.onHoverChange = { [weak self, weak rowView] hovered in
            guard let self, let rowView else { return }
            let row = self.outlineView.row(for: rowView)
            guard row >= 0 else { return }
            let cell = self.outlineView.view(atColumn: 0, row: row, makeIfNecessary: false)
            (cell as? ItemCellView)?.setHovered(hovered)
            (cell as? DividerCellView)?.setHovered(hovered)
        }
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        (item as? SidebarEntry)?.key == .divider ? 18 : Self.rowHeight
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let entry = item as? SidebarEntry else { return nil }
        switch entry.key {
        case .divider:
            let cell = outlineView.makeView(withIdentifier: DividerCellView.identifier, owner: nil) as? DividerCellView
                ?? DividerCellView()
            cell.onClear = { [weak self] in self?.clearToday() }
            return cell
        case .newTab:
            return outlineView.makeView(withIdentifier: NewTabCellView.identifier, owner: nil) as? NewTabCellView
                ?? NewTabCellView()
        case .item:
            let cell = outlineView.makeView(withIdentifier: ItemCellView.identifier, owner: nil) as? ItemCellView
                ?? ItemCellView()
            configure(cell, entry)
            return cell
        }
    }

    /// The active tab's row, or the split holding it.
    func isActive(_ entry: SidebarEntry) -> Bool {
        guard let active = tabs.activeItemID else { return false }
        return entry.itemID == active || entry.panes.contains { $0.id == active }
    }

    private func favicon(_ item: SidebarItem) -> NSImage? {
        let state = tabs.tabStates[item.id]
        return state?.favicon ?? FaviconCache.shared.image(for: state?.faviconURL?.absoluteString ?? item.faviconURL,
                                                           page: state?.url?.absoluteString ?? item.currentURL ?? item.pinnedURL)
    }

    private func configure(_ cell: ItemCellView, _ entry: SidebarEntry) {
        guard let item = entry.item else { return }
        let state = tabs.tabStates[item.id]
        if item.kind == .split {
            cell.configureSplit(item: item, panes: entry.panes.map { pane in
                let liveTitle = tabs.tabStates[pane.id]?.title ?? ""
                return SplitRowTiles.Pane(id: pane.id, title: liveTitle.isEmpty ? pane.displayTitle : liveTitle,
                                          image: favicon(pane), isActive: pane.id == tabs.activeItemID)
            })
        } else {
            cell.configure(item: item, state: state, image: favicon(item))
        }
        cell.title.delegate = self
        cell.onClose = { [weak self] in Task { await self?.actions.close(item) } }
        cell.onSpeaker = { [weak self] in self?.actions.toggleMute(item.id) }
        cell.onBackToPinned = { [weak self] in Task { await self?.actions.resetToPinnedURL(item) } }
    }

    // MARK: Clicks and renaming

    @objc private func rowClicked() {
        let row = outlineView.clickedRow
        guard row >= 0, let entry = outlineView.item(atRow: row) as? SidebarEntry else { return }
        switch entry.key {
        case .newTab:
            onNewTab?()
        case .divider:
            break
        case .item(let id):
            if entry.isFolder {
                toggleFolder(entry)
            } else {
                let target = clickedPane(inRow: row) ?? id
                Task { await tabs.activate(target) }
            }
        }
    }

    /// The split's tab whose tile was clicked. The tiles take no mouse events
    /// themselves, so the row can still be dragged.
    func clickedPane(inRow row: Int) -> SidebarItemID? {
        guard let location = NSApp.currentEvent?.locationInWindow,
              let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ItemCellView,
              !cell.tiles.isHidden else { return nil }
        return cell.tiles.pane(at: cell.tiles.convert(location, from: nil))
    }

    @objc private func rowDoubleClicked() {
        let row = outlineView.clickedRow
        guard row >= 0, let entry = outlineView.item(atRow: row) as? SidebarEntry,
              let item = entry.item, item.section == .pinned else { return }
        beginRename(entry)
    }

    /// Starts editing an item's title in place.
    func beginRename(_ entry: SidebarEntry) {
        let row = outlineView.row(forItem: entry)
        guard row >= 0, let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? ItemCellView
        else { return }
        cell.showTitleForRenaming()
        titleBeforeRename = cell.title.stringValue
        cell.title.isEditable = true
        cell.title.isBordered = false
        cell.title.drawsBackground = false
        cell.title.identifier = NSUserInterfaceItemIdentifier(entry.itemID?.rawValue ?? "")
        outlineView.window?.makeFirstResponder(cell.title)
        cell.title.currentEditor()?.selectAll(nil)
    }

    /// Escape drops the edit. The table would abort it without `controlTextDidEndEditing`,
    /// leaving the title editable and a split's row without its tiles.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)),
              let field = control as? NSTextField, field.isEditable else { return false }
        // First, so that ending the edit cannot save the name.
        field.isEditable = false
        field.abortEditing()
        outlineView.window?.makeFirstResponder(nil)
        refreshVisibleRows()
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field.isEditable,
              let raw = field.identifier?.rawValue, !raw.isEmpty else { return }
        field.isEditable = false
        let title = field.stringValue
        let id = SidebarItemID(raw)
        // A split's tiles return when its name did not change (it has none of its own).
        let keepsName = rows.entry(for: id)?.item?.kind == .split && title == titleBeforeRename
        refreshVisibleRows()
        guard !keepsName else { return }
        Task { await actions.rename(id, to: title) }
    }

    func clearToday() {
        let ids = rows.todayRoots.compactMap(\.itemID)
        Task { await actions.clearToday(ids) }
    }
}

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

    /// Accessibility reads a row's expanded state from here.
    override func isItemExpanded(_ item: Any?) -> Bool {
        if let item, showsOpenTabsOnly?(item) == true { return false }
        return super.isItemExpanded(item)
    }

    override func expandItem(_ item: Any?, expandChildren: Bool) {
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
