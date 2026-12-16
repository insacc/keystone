import AppKit
import BrowserCore
@testable import Sidebar
import Testing

// Collapsing and expanding folders with the arrow keys and through accessibility.

/// Presses an arrow key with the row of `entry` selected.
@MainActor
private func press(_ key: NSEvent.SpecialKey, _ keyCode: UInt16, option: Bool = false, on entry: SidebarEntry,
                   in view: SidebarOutlineView) throws {
    view.selectRowIndexes([view.row(forItem: entry)], byExtendingSelection: false)
    let characters = String(key.unicodeScalar)
    let event = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: option ? [.function, .numericPad, .option] : [.function, .numericPad],
        timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: keyCode))
    view.keyDown(with: event)
}

@MainActor
@Test func arrowKeysCollapseAndExpandAFolderWithAnOpenTab() async throws {
    let list = try await FolderList()
    defer { list.stop() }
    let view = list.outline.outlineView
    for _ in 0..<2 {
        try press(.leftArrow, 123, on: list.entry, in: view)
        try await list.settle { $0.shownTitles == ["A"] }
        try await list.settle { $0.entry.item.map { FolderPayload.decode($0).collapsed } == true }

        try press(.rightArrow, 124, on: list.entry, in: view)
        #expect(list.shownTitles == ["A", "B", "C"])
        try await list.settle { $0.entry.item.map { FolderPayload.decode($0).collapsed } == false }
        #expect(list.shownTitles == ["A", "B", "C"], "still expanded after the store write")
    }
}

@MainActor
@Test func arrowKeysInNestedFolders() async throws {
    let list = try await FolderList()
    defer { list.stop() }
    let view = list.outline.outlineView
    let space = try #require(list.tabs.activeSpaceID)
    let innerID = try #require(await list.outline.actions.newFolder(in: space, parent: list.folder))
    for title in ["D", "E"] {
        _ = try await list.shell.store.createTab(in: space, url: "https://\(title).test/", title: title, section: .pinned,
                                                 parent: innerID, placement: .bottom)
    }
    try await list.settle { $0.outline.rows.entry(for: innerID)?.children.count == 2 }
    let inner = try #require(list.outline.rows.entry(for: innerID))
    await list.tabs.activate(try #require(inner.children.first?.itemID))
    try await list.settle { _ in inner.containsOpenItem }
    let allRows = view.numberOfRows

    // Right on the inner folder expands the outer one too, and the selection stays on it.
    list.outline.setFolderCollapsed(list.entry, true)
    #expect(view.numberOfRows == allRows - 3, "B, C and E are hidden")
    try press(.rightArrow, 124, on: inner, in: view)
    #expect(view.numberOfRows == allRows)
    #expect(view.item(atRow: view.selectedRow) as? SidebarEntry === inner)

    // Option-Right expands everything inside.
    list.outline.setFolderCollapsed(inner, true)
    list.outline.setFolderCollapsed(list.entry, true)
    try press(.rightArrow, 124, on: list.entry, in: view)
    #expect(view.numberOfRows == allRows - 1, "the inner folder stays collapsed")
    list.outline.setFolderCollapsed(list.entry, true)
    try press(.rightArrow, 124, option: true, on: list.entry, in: view)
    #expect(view.numberOfRows == allRows)
    #expect(!inner.isCollapsed)
}

/// The attribute API VoiceOver goes through, the only one the outline's row elements have.
/// Declared here because AppKit marks its own declarations deprecated.
@MainActor
@objc private protocol AccessibilityAttributes {
    @objc(accessibilityAttributeValue:) func attributeValue(_ attribute: String) -> Any?
    @objc(accessibilityIsAttributeSettable:) func isAttributeSettable(_ attribute: String) -> Bool
    @objc(accessibilitySetValue:forAttribute:) func setAttributeValue(_ value: Any?, for attribute: String)
}

/// A row's expanded state as VoiceOver reads and sets it.
@MainActor
private struct DisclosingRow {
    private static let attribute = NSAccessibility.Attribute.disclosing.rawValue
    private let element: any AccessibilityAttributes

    init(_ entry: SidebarEntry, in view: SidebarOutlineView) throws {
        let list = unsafeBitCast(view, to: (any AccessibilityAttributes).self)
        let rows = list.attributeValue(NSAccessibility.Attribute.rows.rawValue) as? NSArray
        let row = try #require(rows?[view.row(forItem: entry)] as? NSObject)
        element = unsafeBitCast(row, to: (any AccessibilityAttributes).self)
    }

    var isExpanded: Bool? { element.attributeValue(Self.attribute) as? Bool }
    /// Asking must not change anything.
    var canChange: Bool { element.isAttributeSettable(Self.attribute) }
    func setExpanded(_ expanded: Bool) { element.setAttributeValue(expanded, for: Self.attribute) }
}

@MainActor
@Test func accessibilityExpandsAFolderShowingOpenTabsOnly() async throws {
    let list = try await FolderList()
    defer { list.stop() }
    let view = list.outline.outlineView
    #expect(try DisclosingRow(list.entry, in: view).isExpanded == true)
    #expect(try DisclosingRow(list.entry, in: view).canChange)
    try await Task.sleep(for: .milliseconds(50))
    #expect(list.shownTitles == ["A", "B", "C"], "asking whether it can collapse does not collapse it")

    try DisclosingRow(list.entry, in: view).setExpanded(false)
    try await list.settle { $0.shownTitles == ["A"] }
    try await list.settle { $0.entry.item.map { FolderPayload.decode($0).collapsed } == true }
    #expect(try DisclosingRow(list.entry, in: view).isExpanded == false, "reads as collapsed")

    try DisclosingRow(list.entry, in: view).setExpanded(true)
    #expect(list.shownTitles == ["A", "B", "C"])
    #expect(try DisclosingRow(list.entry, in: view).isExpanded == true)
    #expect(!list.entry.isCollapsed)
}
