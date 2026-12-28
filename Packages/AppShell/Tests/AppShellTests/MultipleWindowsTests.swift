import AppKit
@testable import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import Foundation
import SwiftUI
import Testing

/// Two real window controllers on one shell, never ordered on screen.
@MainActor
private struct Harness {
    let shell: Shell
    let first: MainWindowController
    let second: MainWindowController
    var tabs: TabManager { shell.tabManager }

    init() async throws {
        shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-windows"))
        shell.registry.library.register(LibrarySection(id: "a", title: "A", icon: "star", order: 0) { EmptyView() })
        await shell.tabManager.start()
        first = shell.addWindow(shell.tabManager.primarySession)
        first.window?.setFrame(NSRect(x: 100, y: 100, width: 1000, height: 650), display: false)
        second = shell.addWindow(await shell.tabManager.makeSession(showing: shell.tabManager.activeSpaceID))
        shell.windowBecameKey(second)
    }

    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func open(_ url: URL, in controller: MainWindowController) async throws -> SidebarItemID {
        shell.windowBecameKey(controller)
        return try #require(await tabs.openTab(url))
    }
}

@MainActor
@Test func newWindowsCascadeInsideTheScreen() {
    let visible = NSRect(x: 0, y: 0, width: 1600, height: 1000)
    let frame = NSRect(x: 100, y: 200, width: 1000, height: 700)
    #expect(MainWindowController.cascadedFrame(from: frame, within: visible)
        == NSRect(x: 122, y: 178, width: 1000, height: 700))
    let corner = NSRect(x: 600, y: 0, width: 1000, height: 700)
    #expect(MainWindowController.cascadedFrame(from: corner, within: visible) == corner, "no room right or below")
    #expect(MainWindowController.cascadedFrame(from: visible.insetBy(dx: -50, dy: -50), within: visible) == visible)
}

@MainActor
@Test func newWindowIsAFileCommandOnceReady() async throws {
    let harness = try await Harness()
    let command = try #require(harness.shell.registry.commands.command("window.new"))
    #expect(command.shortcut == KeyboardShortcut("n"))
    #expect(command.menu == .file)
    #expect(!command.isEnabled(), "the first window is not up yet")
    #expect(harness.shell.registry.shortcuts.conflicts.isEmpty)
    harness.tabs.stop()
}

@MainActor
@Test func theFocusedWindowIsTheOneCommandsAndOverlaysUse() async throws {
    let harness = try await Harness()
    let shell = harness.shell
    #expect(shell.windowController === harness.second)
    #expect(shell.overlays.window === harness.second.window)
    #expect(harness.first.window?.frame.size == harness.second.window?.frame.size)

    let one = try await harness.open(siteA, in: harness.first)
    let two = try await harness.open(siteB, in: harness.second)
    var dismissed = 0
    shell.overlays.show("bar", at: .window(CGRect(x: 0, y: 0, width: 10, height: 10)), options: .init(takesFocus: false),
                        onDismiss: { dismissed += 1 }, content: { Text("") })
    shell.windowBecameKey(harness.second)
    #expect(shell.overlays.isShowing("bar"), "already focused")
    shell.windowBecameKey(harness.first)
    #expect(dismissed == 1)
    #expect(shell.overlays.visibleIDs.isEmpty)
    #expect(shell.overlays.window === harness.first.window)
    #expect(harness.tabs.activeItemID == one)

    // Focus alone changes neither window.
    #expect(harness.first.session?.activeItemID == one)
    #expect(harness.second.session?.activeItemID == two)
    shell.registry.commands.perform("sidebar.toggle")
    #expect(harness.first.isSidebarHidden)
    #expect(!harness.second.isSidebarHidden)
    harness.tabs.stop()
}

@MainActor
@Test func aPageOnScreenElsewhereLeavesANoticeWithShowHere() async throws {
    let harness = try await Harness()
    let (first, second) = (harness.first.root.page, harness.second.root.page)
    let tab = try await harness.open(siteA, in: harness.first)
    let view = try #require(harness.tabs.liveTab(for: tab)?.view)
    await harness.waitFor { view.superview === first.clip }
    #expect(view.superview === first.clip)

    harness.shell.windowBecameKey(harness.second)
    await harness.tabs.activate(tab)
    await harness.waitFor { first.isShowingElsewhere && view.superview === second.clip }
    #expect(first.isShowingElsewhere)
    #expect(view.superview === second.clip)
    #expect(!second.isShowingElsewhere)

    first.elsewhereView.buttonPressed()
    await harness.waitFor { second.isShowingElsewhere && view.superview === first.clip }
    #expect(view.superview === first.clip)
    #expect(!first.isShowingElsewhere)
    #expect(second.isShowingElsewhere)
    #expect(harness.shell.windowController === harness.first)

    // Closing the tab empties both.
    await harness.tabs.close(tab)
    await harness.waitFor { !second.isShowingElsewhere }
    #expect(!second.isShowingElsewhere)
    #expect(second.currentPageView == nil)
    #expect(second.isCardVisible)
    harness.tabs.stop()
}

/// The same view, taken by another window and given back, is added again.
@MainActor
@Test func aViewTakenByAnotherPageAreaIsAddedAgain() {
    let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    let (first, second) = (PageContainerView(frame: frame), PageContainerView(frame: frame))
    let page = NSView()
    first.show(page, crashed: false)
    second.show(page, crashed: false)
    #expect(page.superview === second.clip)
    first.show(page, crashed: false)
    #expect(page.superview === first.clip)
    // The other area letting go late must not pull it out.
    second.showElsewhere {}
    #expect(page.superview === first.clip)
}

@MainActor
@Test func theLibraryOpensInTheFocusedWindowOnlyAndClosesWithFocus() async throws {
    let harness = try await Harness()
    let library = harness.shell.registry.library
    harness.shell.windowBecameKey(harness.first)
    library.show("a")
    await harness.waitFor { harness.first.root.isWidened }
    #expect(harness.first.root.isWidened)
    #expect(!harness.second.root.isWidened)
    harness.shell.windowBecameKey(harness.second)
    #expect(!library.isPresented)
    await harness.waitFor { !harness.first.root.isWidened }
    #expect(!harness.first.root.isWidened)
    #expect(!harness.second.root.isWidened)
    harness.tabs.stop()
}

@MainActor
@Test func closingWindowsHandsOverFocusOverlaysAndTheSavedFrame() async throws {
    let harness = try await Harness()
    let shell = harness.shell
    let tab = try await harness.open(siteA, in: harness.second)
    let view = try #require(harness.tabs.liveTab(for: tab)?.view)
    await harness.waitFor { view.superview != nil }
    let firstWindow = try #require(harness.first.window)
    let secondWindow = try #require(harness.second.window)

    // Only the first window's frame is saved while it is open.
    secondWindow.setFrame(NSRect(x: 60, y: 80, width: 900, height: 600), display: false)
    #expect(harness.tabs.windowStateSnapshot.frame?.width == Double(firstWindow.frame.width))

    #expect(harness.first.windowShouldClose(firstWindow))
    shell.windowBecameKey(harness.first)
    harness.first.windowWillClose(Notification(name: NSWindow.willCloseNotification))
    #expect(shell.windowControllers.count == 1)
    #expect(shell.windowController === harness.second)
    #expect(shell.overlays.window === secondWindow)
    #expect(harness.tabs.activeItemID == tab)
    #expect(view.superview === harness.second.root.page.clip)
    #expect(harness.tabs.windowStateSnapshot.frame?.width == Double(secondWindow.frame.width))
    harness.tabs.stop()
}

@MainActor
@Test func aClosedWindowLetsGoOfItsPage() async throws {
    let harness = try await Harness()
    let tab = try await harness.open(siteA, in: harness.second)
    let view = try #require(harness.tabs.liveTab(for: tab)?.view)
    await harness.waitFor { view.superview != nil }
    harness.second.windowWillClose(Notification(name: NSWindow.willCloseNotification))
    #expect(view.superview == nil)
    #expect(harness.tabs.liveTab(for: tab) != nil)
    #expect(harness.shell.windowController === harness.first)
    harness.tabs.stop()
}
