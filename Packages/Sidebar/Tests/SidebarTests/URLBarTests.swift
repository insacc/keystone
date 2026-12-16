import AppKit
import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Sidebar
import SwiftUI
import Testing

/// Lets state streams, observation and SwiftUI deliver.
@MainActor
private func settle() async {
    try? await Task.sleep(for: .milliseconds(150))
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
    await settle()
    let field = try #require(urlField(in: host))
    #expect(field.stringValue == "a.example")

    page.load(siteB)
    await settle()
    #expect(field.stringValue == "b.example")

    // Text being typed stays; the new address shows once editing ends.
    field.beginEditing(newTab: false)
    field.stringValue = "typed"
    page.load(siteC)
    await settle()
    #expect(field.stringValue == "typed")
    field.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
    #expect(field.stringValue == "c.example")
}
