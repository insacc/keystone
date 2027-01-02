import AppKit
@testable import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import Foundation
import SwiftUI
import Testing

// MARK: Ending a session

@MainActor
@Test func closingTheLastWindowEndsTheSession() async throws {
    final class Component {}
    weak var component: Component?
    var tornDown = 0
    let harness = try await IncognitoHarness { registry in
        let object = Component()
        component = object
        registry.keepAlive(object)
        // Holds the registry from one of its own commands, as Essentials does.
        registry.commands.register(Command(id: "test.cycle", title: "Cycle") { _ = registry.commands })
        registry.onTearDown { tornDown += 1 }
    }
    defer { harness.stop() }
    weak var released: Shell?
    var pages: [FakeTab] = []  // two tabs and a popup
    var endedStore: BrowserStore?
    do {
        let (shell, controller) = try await harness.openSession()
        released = shell
        let first = try await harness.open(secretSite, in: shell)
        let second = try await harness.open(siteB, in: shell)
        let popup = first.simulatePopup(siteC)
        #expect(harness.presented.count == 1, "the popup's window")
        pages = [first, second, popup]
        endedStore = shell.store
        #expect(component != nil)
        #expect(try harness.close(controller))
    }
    let store = try #require(endedStore)
    #expect(!harness.incognito.isOpen)
    #expect(pages.count == 3)
    #expect(pages.allSatisfy { $0.isClosed })
    #expect(pages.first?.fakeProfile.tabs.isEmpty == true)
    #expect(harness.engine.incognitoProfiles.isEmpty)
    await #expect(throws: (any Error).self) { try await store.setSetting("a", to: 1) }
    #expect(tornDown == 1)
    #expect(component == nil)
    #expect(await becomesTrue { released == nil })
    #expect(released == nil, "nothing keeps an ended session in memory")
    #expect(harness.terminations == 0)
}

@MainActor
@Test func aNewSessionStartsEmpty() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let (first, window) = try await harness.openSession()
    let old = try await harness.open(secretSite, in: first).fakeProfile
    await old.cookies.setCookie(EngineCookie(name: "login", value: "1", domain: "secret.example"), for: secretSite)
    old.permissions.set(.allow, for: "https://secret.example", kind: .camera)
    try harness.close(window)

    let (second, _) = try await harness.openSession()
    #expect(second !== first)
    let space = try #require(second.tabManager.activeSpace)
    #expect(space.name == "Incognito")
    #expect(space.icon == "eyeglasses")
    #expect(try await second.store.items(in: space.id).isEmpty)
    let new = try await harness.open(secretSite, in: second).fakeProfile
    #expect(new !== old)
    #expect(new.id != old.id)
    #expect(await new.cookies.cookies(for: nil).isEmpty)
    #expect(new.permissions.decisions.isEmpty)
}

/// Work still running when the session ends must not load a page in a new profile.
@MainActor
@Test func nothingLoadsAfterTheSessionEnded() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let (shell, window) = try await harness.openSession()
    _ = try await harness.open(secretSite, in: shell)
    let item = try #require(shell.tabManager.activeItemID)
    let tabs = shell.tabManager
    try harness.close(window)
    await tabs.activate(item)
    await tabs.openTab(siteB, activate: false)
    await shell.newWindow()
    #expect(tabs.liveTabs.isEmpty)
    #expect(shell.windowControllers.isEmpty)
    #expect(harness.engine.incognitoProfiles.isEmpty)
}

/// The store has saved a tab, but the task opening it has not resumed when the session ends.
@MainActor
@Test(arguments: [true, false]) func aTabBeingOpenedDoesNotLoadAfterTheSessionEnded(activate: Bool) async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let (shell, window) = try await harness.openSession()
    let tabs = shell.tabManager
    let opening = Task { await tabs.openTab(siteB, activate: activate) }
    await Task.yield()  // runs up to the write
    blockMainThread(seconds: 0.3)  // the write finishes; its caller cannot resume yet
    #expect(tabs.itemsByID.isEmpty, "not resumed yet")
    try harness.close(window)
    #expect(await opening.value == nil || activate)
    #expect(tabs.itemsByID.values.map(\.currentURL) == [siteB.absoluteString], "the write had succeeded")
    #expect(tabs.liveTabs.isEmpty)
    #expect(harness.engine.allTabs.isEmpty)
    #expect(harness.engine.incognitoProfiles.isEmpty)
}

@MainActor
@Test func detachedPagesDoNotOpenOrMoveInAfterTheSessionEnded() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let (shell, window) = try await harness.openSession()
    let tabs = shell.tabManager
    let space = try #require(tabs.activeSpaceID)
    let page = try #require(tabs.makeDetachedTab(url: siteB) as? FakeTab)
    let moving = Task { await tabs.adopt(page, into: space) }
    await Task.yield()
    blockMainThread(seconds: 0.3)
    try harness.close(window)
    #expect(await moving.value == nil)
    #expect(page.isClosed)
    #expect(tabs.makeDetachedTab(url: siteB) == nil)
    #expect(harness.engine.incognitoProfiles.isEmpty)
}

@MainActor
private func blockMainThread(seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

@MainActor
@Test func endingTheSessionStopsItsIconRequests() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let (shell, window) = try await harness.openSession()
    let favicons = shell.tabManager.favicons
    #expect(!favicons.isStopped)
    try harness.close(window)
    #expect(favicons.isStopped)
    #expect(!harness.main.tabManager.favicons.isStopped)
}

// MARK: Closing the last normal window

@MainActor
@Test func theLastNormalWindowHidesWhileAnIncognitoOneIsOpen() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let tab = try await harness.open(siteA, in: harness.main)
    let item = try #require(harness.main.tabManager.activeItemID)
    let (shell, _) = try await harness.openSession()
    harness.main.windowBecameKey(harness.window)
    let store = harness.main.store
    await store.flush()
    store.flushInterval = .seconds(3600)  // only hiding can save this in time
    store.updateTab(item, title: "Unsaved")

    #expect(try !harness.close(harness.window))
    #expect(harness.main.isWindowHidden)
    #expect(harness.main.windowControllers.count == 1)
    #expect(await becomesTrue { (try? await store.item(item)?.title) == "Unsaved" })
    #expect(harness.terminations == 0)
    #expect(!tab.isClosed)
    #expect(shell.ownsMenuBar, "shortcuts must not act on the hidden window")

    // New Window brings it back, from the incognito window too.
    #expect(harness.presented.isEmpty)
    await harness.main.newWindow()
    #expect(!harness.main.isWindowHidden)
    #expect(harness.main.windowControllers.count == 1)
    #expect(harness.presented.count == 1)
    #expect(harness.presented.first === harness.window)
    #expect(harness.main.ownsMenuBar)
    await harness.main.newWindow()
    #expect(harness.main.windowControllers.count == 2, "a visible window gets company again")
}

@MainActor
@Test func closingTheLastIncognitoWindowQuitsWhenTheNormalOneIsHidden() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    _ = try await harness.open(siteA, in: harness.main)
    let item = try #require(harness.main.tabManager.activeItemID)
    let (_, controller) = try await harness.openSession()
    try harness.close(harness.window)
    let store = harness.main.store
    await harness.main.tabManager.saveNow()
    await store.flush()
    store.flushInterval = .seconds(3600)
    store.updateTab(item, title: "Saved on quit")

    var pendingAtTheEnd: Int?
    harness.main.terminate = { pendingAtTheEnd = store.pendingUpdateCount }
    #expect(try !harness.close(controller), "the app ends, not the window")
    #expect(await becomesTrue { pendingAtTheEnd != nil })
    #expect(pendingAtTheEnd == 0, "saved before quitting")
    #expect(try await store.item(item)?.title == "Saved on quit")
}

/// A Quick Window is a normal window: a link opened in one must not go down with the session.
@MainActor
@Test func aLinkInAQuickWindowBringsTheHiddenWindowBack() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    await harness.main.showWindow()
    let window = try #require(harness.main.windowControllers.last)
    harness.main.windowBecameKey(window)
    #expect(try harness.close(harness.window))
    let (_, controller) = try await harness.openSession()
    var shownBefore: Int?
    harness.main.registry.externalLinks.register("test") { _ in .quickWindow }
    harness.main.registry.externalLinks.presentQuickWindow = { _ in shownBefore = harness.presented.count }

    let shown = harness.presented.count
    harness.main.openExternal([ExternalLink(url: siteA)])
    #expect(shownBefore == shown, "a window on screen stays where it is")

    #expect(try !harness.close(window))
    #expect(harness.main.isWindowHidden)
    harness.main.openExternal([ExternalLink(url: siteA)])
    #expect(!harness.main.isWindowHidden)
    #expect(shownBefore == shown + 1, "the browser window first, the Quick Window in front of it")
    #expect(harness.presented.last === window)
    #expect(harness.main.ownsMenuBar)

    #expect(try harness.close(controller), "the session ends by itself")
    await settle()
    #expect(harness.terminations == 0)
}

@MainActor
@Test func withoutIncognitoTheLastWindowStillQuits() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    #expect(try !harness.close(harness.window))
    #expect(!harness.main.isWindowHidden)
    #expect(await becomesTrue { harness.terminations == 1 })
}

// MARK: The window

@MainActor
@Test func incognitoWindowsAreDarkAndLeaveTheNormalThemeAlone() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let palette = Palette.current
    let (_, controller) = try await harness.openSession()
    let window = try #require(controller.window)
    #expect(window.title == "Keystone (Incognito)")
    #expect(!window.isRestorable)
    #expect(window.appearance?.name == .darkAqua)
    #expect(Palette.current == palette)
    #expect(harness.window.window?.title == "Keystone")
    #expect(harness.window.root.page.emptyView == nil)
}

@MainActor
@Test func theNoticeShowsOnlyWhileTheCardIsEmpty() async throws {
    let harness = try await IncognitoHarness()
    defer { harness.stop() }
    let (shell, controller) = try await harness.openSession()
    let page = controller.root.page
    let notice = try #require(page.emptyView)
    #expect(!notice.isHidden)
    _ = try await harness.open(secretSite, in: shell)
    #expect(await becomesTrue { notice.isHidden })
    #expect(notice.isHidden)
    await shell.tabManager.closeActive()
    #expect(await becomesTrue { !notice.isHidden })
    page.show(nil, crashed: true)
    #expect(notice.isHidden)
    page.showElsewhere {}
    #expect(notice.isHidden)
    page.show(nil, crashed: false)
    #expect(!notice.isHidden)
}

/// The page card is at least 284 x 404 pt: the split keeps 300 pt for the page, less its margins.
@MainActor
@Test func theNoticeFitsTheSmallestWindow() {
    let margins = 2 * (PageContainerView.inset + 20)
    let text = NSHostingView(rootView: IncognitoNoticeText().frame(width: 300 - margins))
    #expect(text.fittingSize.height > 100, "measured")
    #expect(text.fittingSize.height <= Metrics.minimumWindowSize.height - margins)
}
