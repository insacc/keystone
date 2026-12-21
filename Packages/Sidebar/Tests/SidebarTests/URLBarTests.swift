import AppKit
import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Sidebar
import SwiftUI
import Testing

/// Gives state streams, observation and SwiftUI a chance to deliver. Use it only
/// before checking that something did *not* change; otherwise use `eventually`.
@MainActor
private func settle() async {
    try? await Task.sleep(for: .milliseconds(150))
}

/// Waits for asynchronous work; false after five seconds, so a loaded machine
/// slows the test down instead of failing it.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<250 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@MainActor
private func urlField(in view: NSView) -> URLField? {
    (view as? URLField) ?? view.subviews.lazy.compactMap { urlField(in: $0) }.first
}

/// Following a link keeps the same engine tab; the address must still change, with no
/// click or tab switch to prompt a redraw.
@MainActor
@Test func urlBarFollowsNavigationInTheSameTab() async throws {
    let siteA = try #require(URL(string: "https://a.example/"))
    let siteB = try #require(URL(string: "https://www.b.example/watch"))
    let siteC = try #require(URL(string: "http://c.example/"))
    let tabs = TabManager(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                          engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-test"))
    await tabs.start()
    defer { tabs.stop() }
    let id = try #require(await tabs.openTab(siteA))
    let page = try #require(tabs.liveTab(for: id) as? FakeTab)

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled],
                          backing: .buffered, defer: false)
    let host = NSHostingView(rootView: SidebarHeader(tabs: tabs, address: AddressBarModel()))
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    #expect(await eventually { urlField(in: host)?.stringValue == "a.example" })
    let field = try #require(urlField(in: host))
    #expect(field.stringValue == "a.example")

    page.load(siteB)
    #expect(await eventually { field.stringValue == "b.example" })
    #expect(field.stringValue == "b.example")

    // Text being typed stays; the new address shows once editing ends.
    field.beginEditing(newTab: false)
    field.stringValue = "typed"
    page.load(siteC)
    #expect(await eventually { field.currentURL == siteC }, "the navigation reached the field")
    await settle()
    #expect(field.stringValue == "typed")
    field.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
    #expect(field.stringValue == "c.example")
}

/// An address that doesn't fit ends with an ellipsis instead of being clipped; only the URL
/// being edited scrolls, and truncation returns however editing ends.
@MainActor
@Test(arguments: [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)), nil])
func urlFieldTruncatesUnlessEditing(endingWith command: Selector?) throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled],
                          backing: .buffered, defer: false)
    let field = URLField()
    field.frame = NSRect(x: 0, y: 0, width: 80, height: 16)
    window.contentView?.addSubview(field)
    field.currentURL = URL(string: "https://developer.mozilla.org/en-US/docs/Web")
    let cell = try #require(field.cell)
    #expect(field.lineBreakMode == .byTruncatingTail)
    #expect(!cell.isScrollable)

    field.beginEditing(newTab: false)
    #expect(field.isEditing)
    #expect(cell.isScrollable)
    #expect(!cell.wraps)
    let editor = try #require(field.currentEditor() as? NSTextView)
    #expect(editor.selectedRange().length == field.stringValue.utf16.count)

    if let command {
        #expect(field.control(field, textView: editor, doCommandBy: command))
    } else {
        window.makeFirstResponder(nil)
    }
    #expect(!field.isEditing)
    #expect(field.stringValue == "developer.mozilla.org")
    #expect(field.lineBreakMode == .byTruncatingTail)
    #expect(!cell.isScrollable)
}
