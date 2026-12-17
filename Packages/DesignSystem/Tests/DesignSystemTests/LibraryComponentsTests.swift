import AppKit
@testable import DesignSystem
import SwiftUI
import Testing

/// Legacy scrollers would draw an opaque track over the themed sidebar.
@MainActor
@Test func libraryListsKeepOverlayScrollers() async throws {
    let pane = LibraryPane(title: "Title") { EmptyView() } content: {
        ForEach(0..<200, id: \.self) { Text("Row \($0)") }
    }
    let view = NSHostingView(rootView: pane)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 400), styleMask: [.titled],
                          backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    let scroll = try #require(descendant(of: view, as: NSScrollView.self))
    #expect(scroll.scrollerStyle == .overlay)
    scroll.scrollerStyle = .legacy
    #expect(scroll.scrollerStyle == .overlay, "stays overlay when the system setting changes")
}

@MainActor
private func descendant<T: NSView>(of view: NSView, as type: T.Type) -> T? {
    for subview in view.subviews {
        if let match = subview as? T ?? descendant(of: subview, as: type) { return match }
    }
    return nil
}
