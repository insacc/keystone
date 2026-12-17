import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import Foundation
@testable import Sidebar
import SwiftUI
import Testing

@MainActor
private struct Harness {
    let shell: Shell
    let container: SidebarContainerView
    let window: NSWindow
    var library: LibraryRegistry { shell.registry.library }

    init() async throws {
        shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-sidebar-library"))
        await shell.tabManager.start()
        shell.registry.library.register(LibrarySection(id: "a", title: "Section", icon: "star", order: 1) {
            LibraryPane(title: "Section", searchPrompt: "Search", query: .constant("")) { EmptyView() } content: { EmptyView() }
        })
        container = SidebarContainerView(shell: shell)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600), styleMask: [.titled],
                          backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = container
    }

    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func finish() {
        container.favorites.stop()
        shell.tabManager.stop()
    }
}

@MainActor
@Test func libraryTakesThePlaceOfTheTabs() async throws {
    let harness = try await Harness()
    let container = harness.container
    #expect(container.libraryView == nil)
    harness.library.show("a")
    await harness.waitFor { container.libraryView != nil }
    container.layoutSubtreeIfNeeded()
    let view = try #require(container.libraryView)
    #expect(view.frame == container.bounds)
    #expect(container.subviews.filter { !$0.isHidden } == [view])
    harness.library.close()
    await harness.waitFor { container.libraryView == nil }
    #expect(container.libraryView == nil)
    #expect(container.subviews.allSatisfy { !$0.isHidden })
    harness.finish()
}

@MainActor
@Test func libraryClosesWhenAnotherTabOrSpaceIsShown() async throws {
    let harness = try await Harness()
    let tabs = harness.shell.tabManager
    harness.library.show("a")
    await harness.waitFor { harness.container.libraryView != nil }
    _ = await tabs.openTab(try #require(URL(string: "https://background.test/")), activate: false)
    try await Task.sleep(for: .milliseconds(50))
    #expect(harness.library.isPresented, "a background tab leaves it open")

    _ = await tabs.openTab(try #require(URL(string: "https://front.test/")))
    await harness.waitFor { !harness.library.isPresented }
    #expect(!harness.library.isPresented)

    let space = try await tabs.store.createSpace(name: "Work")
    await harness.waitFor { tabs.spaces.contains { $0.id == space.id } }
    harness.library.show("a")
    await tabs.switchToSpace(space.id)
    await harness.waitFor { !harness.library.isPresented }
    #expect(!harness.library.isPresented)
    harness.finish()
}

@MainActor
@Test func escapeInTheLibrarySearchFieldClosesIt() async throws {
    let harness = try await Harness()
    harness.library.show("a")
    await harness.waitFor { harness.container.libraryView != nil }
    harness.container.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    let view = try #require(harness.container.libraryView)
    let field = try #require(textField(in: view))
    harness.window.makeFirstResponder(field)
    let editor = try #require(field.currentEditor() as? NSTextView)
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: harness.window.windowNumber, context: nil, characters: "\u{1B}",
                                               charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
    editor.keyDown(with: escape)
    await harness.waitFor { !harness.library.isPresented }
    #expect(!harness.library.isPresented)
    harness.finish()
}

@MainActor
private func textField(in view: NSView) -> NSTextField? {
    for subview in view.subviews {
        if let field = subview as? NSTextField, field.isEditable { return field }
        if let field = textField(in: subview) { return field }
    }
    return nil
}
