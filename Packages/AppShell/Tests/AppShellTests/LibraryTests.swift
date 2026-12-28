import AppKit
@testable import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import Foundation
import SwiftUI
import Testing

@MainActor
private func section(_ id: String, order: Int, title: String = "") -> LibrarySection {
    LibrarySection(id: id, title: title, icon: "star", order: order) { EmptyView() }
}

@MainActor
@Test func librarySectionsAreOrderedAndReplacedByID() {
    let library = LibraryRegistry()
    library.register(section("b", order: 20))
    library.register(section("a", order: 10, title: "Old"))
    library.register(section("a", order: 10, title: "New"))
    #expect(library.sections.map(\.id) == ["a", "b"])
    #expect(library.sections.first?.title == "New")
}

@MainActor
@Test func libraryRemembersItsSectionAndIgnoresUnknownOnes() {
    let library = LibraryRegistry()
    library.register(section("a", order: 10))
    library.show("missing")
    #expect(!library.isPresented)
    #expect(library.selectedID == nil)
    library.show("a")
    #expect(library.isPresented)
    library.close()
    #expect(!library.isPresented)
    #expect(library.selectedID == "a")
}

/// A real window controller on a shell, never ordered on screen.
@MainActor
private struct Harness {
    let shell: Shell
    let controller: MainWindowController
    var library: LibraryRegistry { shell.registry.library }
    var root: RootSplitViewController { controller.root }

    init() throws {
        shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-library"))
        shell.registry.library.register(section("a", order: 10))
        shell.registry.sidebarContent.setContent { _, _ in NSView() }
        controller = MainWindowController(shell: shell)
        controller.window?.layoutIfNeeded()
    }

    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        root.view.layoutSubtreeIfNeeded()
    }
}

@MainActor
@Test func libraryWidensTheSidebarAndRestoresIt() async throws {
    let harness = try Harness()
    let root = harness.root
    var saved: [CGFloat] = []
    root.onSidebarResize = { saved.append($0) }
    let width = root.sidebarWidth

    harness.library.show("a")
    await harness.waitFor { root.isWidened }
    #expect(abs(root.sidebarWidth - Metrics.libraryWidth) < 1.5)
    // Dragging the divider is allowed within the range, but not remembered.
    root.splitView.setPosition(350, ofDividerAt: 0)
    root.view.layoutSubtreeIfNeeded()
    #expect(abs(root.sidebarWidth - 350) < 1.5)
    root.splitView.setPosition(250, ofDividerAt: 0)
    root.view.layoutSubtreeIfNeeded()
    #expect(abs(root.sidebarWidth - Metrics.libraryMinimumWidth) < 1.5)

    harness.library.close()
    await harness.waitFor { !root.isWidened }
    #expect(abs(root.sidebarWidth - width) < 1.5)
    #expect(saved.allSatisfy { abs($0 - width) < 1.5 }, "the Library's width is never saved: \(saved)")
}

@MainActor
@Test func libraryFitsTheSmallestWindow() async throws {
    let harness = try Harness()
    harness.controller.window?.setContentSize(Metrics.minimumWindowSize)
    harness.controller.window?.layoutIfNeeded()
    harness.library.show("a")
    await harness.waitFor { harness.root.isWidened }
    #expect(harness.root.sidebarWidth >= Metrics.libraryMinimumWidth)
    #expect(harness.root.page.frame.width >= 299)
    #expect(abs(harness.root.view.frame.width - Metrics.minimumWindowSize.width) < 1.5, "the window keeps its size")
}

@MainActor
@Test func libraryShowsAHiddenSidebarAndHidesItAgain() async throws {
    let harness = try Harness()
    let controller = harness.controller
    let width = harness.root.sidebarWidth
    controller.setSidebarHidden(true, animated: false)
    harness.library.show("a")
    await harness.waitFor { harness.root.isWidened }
    #expect(!controller.isSidebarHidden)
    #expect(controller.window?.standardWindowButton(.closeButton)?.isHidden == false)
    harness.library.close()
    await harness.waitFor { controller.isSidebarHidden }
    #expect(controller.isSidebarHidden)
    #expect(abs(harness.root.sidebarWidth - width) < 1.5)
}

@MainActor
@Test func hidingTheSidebarClosesTheLibrary() async throws {
    let harness = try Harness()
    let width = harness.root.sidebarWidth
    harness.library.show("a")
    await harness.waitFor { harness.root.isWidened }
    harness.controller.setSidebarHidden(true, animated: false)
    #expect(!harness.library.isPresented)
    #expect(!harness.root.isWidened)
    #expect(abs(harness.root.sidebarWidth - width) < 1.5)
    // Shown again, it stays shown: the Library did not hide it.
    try await Task.sleep(for: .milliseconds(50))
    harness.controller.setSidebarHidden(false, animated: false)
    harness.root.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    #expect(!harness.controller.isSidebarHidden)
    #expect(abs(harness.root.sidebarWidth - width) < 1.5)
}
