import AppKit
import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import QuickWindow
import Testing

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
private struct Harness {
    let store: BrowserStore
    let tabs: TabManager
    let registry = FeatureRegistry()
    let components: QuickWindowComponents

    init() async throws {
        store = try BrowserStore.inMemory()
        tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-quick"))
        components = QuickWindowComponents(tabs: tabs, overlays: nil)
        components.install(in: registry)
        await tabs.start()
        await components.loadSettings()
    }

    var space: SpaceID { tabs.activeSpaceID ?? SpaceID("") }
}

@Test func peekIsForCrossSiteClicksFromPinnedTabsAndFavorites() {
    #expect(PeekPolicy.site(URL(string: "https://mail.google.com/x")) == "google.com")
    #expect(PeekPolicy.site(URL(string: "https://www.bbc.co.uk/news")) == "bbc.co.uk")
    #expect(PeekPolicy.site(URL(string: "https://github.com")) == "github.com")
    #expect(PeekPolicy.site(URL(string: "http://127.0.0.1:8080/")) == "127.0.0.1")

    let gmail = URL(string: "https://mail.google.com/mail/u/0")
    let other = URL(string: "https://news.example.com/story")!
    let sameSite = URL(string: "https://docs.google.com/document/1")!
    #expect(PeekPolicy.shouldPeek(from: gmail, to: other, userGesture: true, isRedirect: false, isPinnedOrFavorite: true))
    #expect(!PeekPolicy.shouldPeek(from: gmail, to: sameSite, userGesture: true, isRedirect: false,
                                   isPinnedOrFavorite: true))
    #expect(!PeekPolicy.shouldPeek(from: gmail, to: other, userGesture: true, isRedirect: false,
                                   isPinnedOrFavorite: false))
    #expect(!PeekPolicy.shouldPeek(from: gmail, to: other, userGesture: false, isRedirect: false,
                                   isPinnedOrFavorite: true))
    #expect(!PeekPolicy.shouldPeek(from: gmail, to: other, userGesture: true, isRedirect: true,
                                   isPinnedOrFavorite: true))
    #expect(!PeekPolicy.shouldPeek(from: gmail, to: URL(string: "mailto:a@b.c")!, userGesture: true,
                                   isRedirect: false, isPinnedOrFavorite: true))
    #expect(PeekView.cardFrame(in: CGSize(width: 1000, height: 800)) == CGRect(x: 75, y: 60, width: 850, height: 680))
}

@MainActor
@Test func externalLinksFollowTheSetting() async throws {
    let harness = try await Harness()
    let link = ExternalLink(url: URL(string: "https://slack-link.example/")!)
    #expect(harness.registry.externalLinks.destination(for: link) == .quickWindow, "Quick Window by default")
    harness.components.setTarget(.currentSpace)
    #expect(harness.registry.externalLinks.destination(for: link) == .currentSpace)
    harness.components.setTarget(.space(harness.space))
    #expect(harness.registry.externalLinks.destination(for: link) == .space(harness.space))
    // An Air Traffic Control rule (lower order) wins over the default.
    harness.registry.externalLinks.register("air-traffic", order: 10) { _ in .quickWindow }
    #expect(harness.registry.externalLinks.destination(for: link) == .quickWindow)

    // The setting persists, and the last of several quick changes wins.
    await harness.components.settingsSave?.value
    let saved = try await harness.store.setting(ExternalLinkTarget.settingKey, as: ExternalLinkTarget.self)
    #expect(saved == .space(harness.space))
    #expect(harness.registry.commands.command("quickWindow.new")?.shortcut
            == KeyboardShortcut("n", modifiers: [.command, .option]))
    #expect(harness.registry.shortcuts.conflicts.isEmpty)
    harness.tabs.stop()
}

@Test func theLinkSettingKeepsItsStoredName() throws {
    // Settings saved before the rename say "littleArc"; they must still load as Quick Window.
    let saved = Data(#"{"littleArc":{}}"#.utf8)
    #expect(try JSONDecoder().decode(ExternalLinkTarget.self, from: saved) == .quickWindow)
    let encoded = try #require(String(data: try JSONEncoder().encode(ExternalLinkTarget.quickWindow), encoding: .utf8))
    #expect(encoded == #"{"littleArc":{}}"#)
}

/// Acceptance (model level): a link from another app opens a Quick Window and
/// moves into the space; closing a Quick Window archives its page.
@MainActor
@Test func quickWindowMovesIntoTheSpaceOrArchivesOnClose() async throws {
    let harness = try await Harness()
    let controller = try #require(harness.components.open(URL(string: "https://slack-link.example/thread")!))
    #expect(harness.components.windows.count == 1)
    #expect(controller.window?.frame.size == QuickWindowController.size)
    #expect(controller.window?.level == .normal, "other apps can come in front")
    #expect(harness.tabs.contents.flattened.isEmpty, "Quick Window pages are not in the sidebar")

    controller.moveToSpace(nil)
    await waitFor { harness.tabs.contents.flattened.count == 1 }
    let moved = try #require(harness.tabs.contents.flattened.first)
    #expect(moved.currentURL?.contains("slack-link.example/thread") == true)
    #expect(harness.tabs.activeItemID == moved.id)
    #expect(harness.tabs.liveTab(for: moved.id) === controller.tab)
    #expect(harness.components.windows.isEmpty)

    let second = try #require(harness.components.open(URL(string: "https://mail-link.example/")!))
    second.window?.close()
    for _ in 0..<100 where (try await harness.store.archiveEntries()).isEmpty {
        try await Task.sleep(for: .milliseconds(10))
    }
    let entry = try #require(try await harness.store.archiveEntries().first)
    #expect(entry.url.contains("mail-link.example"))
    #expect(harness.tabs.contents.flattened.count == 1, "the archived page does not stay in the sidebar")

    // ⌥⌘N: an empty Quick Window.
    let empty = try #require(harness.components.open(nil))
    #expect(empty.tab.state.url == nil)
    empty.window?.close()
    harness.tabs.stop()
}

/// The real engine reports about:blank for a browser made without a URL; the
/// fake one reports nil. Both count as empty. The window is never shown.
@MainActor
@Test(arguments: [nil, "about:blank"])
func anEmptyQuickWindowIgnoresOpenInSpace(address: String?) async throws {
    let harness = try await Harness()
    let tab = try #require(harness.tabs.makeDetachedTab(url: address.flatMap { URL(string: $0) }))
    let controller = QuickWindowController(tab: tab, tabs: harness.tabs, focusAddress: false)
    var isClosed = false
    controller.onClose = { _ in isClosed = true }
    let window = try #require(controller.window)
    let commandO = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: "o", charactersIgnoringModifiers: "o", isARepeat: false, keyCode: 31))

    let button = try #require(openInButton(of: controller))
    #expect(button.sendAction(button.action, to: button.target))
    let choices = button.menu.items.indices.filter { !button.menu.items[$0].isSeparatorItem }
    #expect(choices.count == 2, "the current space's item and the space itself")
    for choice in choices { button.menu.performActionForItem(at: choice) }
    #expect(window.performKeyEquivalent(with: commandO), "the main menu's Open File must not see it")
    #expect(!isClosed)
    #expect(tab.view.window === window, "the page stays in its window")

    // Once a page has loaded, the same window moves it into the space.
    tab.load(URL(string: "https://loaded.example/")!)
    #expect(button.sendAction(button.action, to: button.target))
    #expect(isClosed)
    await waitFor { harness.tabs.activeItemID != nil && !harness.tabs.contents.flattened.isEmpty }
    #expect(harness.tabs.activeTab === tab)
    #expect(harness.tabs.contents.flattened.map(\.currentURL) == ["https://loaded.example/"],
            "the ignored attempts added no tab")
    harness.tabs.stop()
}

@MainActor
private func openInButton(of controller: QuickWindowController) -> NSComboButton? {
    func find(in view: NSView) -> NSComboButton? {
        (view as? NSComboButton) ?? view.subviews.lazy.compactMap(find).first
    }
    return controller.window?.contentView.flatMap(find)
}

@MainActor
@Test func openInLabelMovesThePageAndLeavesItSizedByFrame() async throws {
    let harness = try await Harness()
    let controller = try #require(harness.components.open(URL(string: "https://label.example/")!))
    let button = try #require(openInButton(of: controller))
    #expect(button.style == .split)

    #expect(button.sendAction(button.action, to: button.target))
    #expect(harness.components.windows.isEmpty, "one click closes the Quick Window")
    await waitFor { harness.tabs.activeTab === controller.tab }
    #expect(harness.tabs.activeTab === controller.tab)

    // The main window sizes pages by frame: the page must take one and follow its superview.
    let page = controller.tab.view
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let content = try #require(window.contentView)
    page.frame = content.bounds
    page.autoresizingMask = [.width, .height]
    content.addSubview(page)
    window.setContentSize(NSSize(width: 500, height: 300))
    window.layoutIfNeeded()
    #expect(page.translatesAutoresizingMaskIntoConstraints)
    #expect(page.frame == content.bounds)
    harness.tabs.stop()
}

@MainActor
@Test func openInNamesTheActiveSpaceAndListsTheSpaces() async throws {
    let harness = try await Harness()
    let home = try #require(harness.tabs.activeSpace)
    let work = try await harness.store.createSpace(name: "Work")
    await waitFor { harness.tabs.spaces.count == 2 }
    let controller = try #require(harness.components.open(URL(string: "https://menu.example/")!))
    let button = try #require(openInButton(of: controller))
    #expect(button.title == "Open in \(home.name)", "the real name as soon as the window opens")
    #expect(button.menu.items.map(\.title)
            == ["Open in \(home.name)", ""] + harness.tabs.spaces.map(\.name))

    await harness.tabs.switchToSpace(work.id)
    await waitFor { button.title == "Open in Work" }
    #expect(button.title == "Open in Work")
    try await harness.store.renameSpace(work.id, to: "Office")
    await waitFor { button.title == "Open in Office" }
    #expect(button.title == "Open in Office")

    // Choosing another space moves the page there and switches to it.
    button.menu.performActionForItem(at: try #require(button.menu.items.lastIndex { $0.title == home.name }))
    await waitFor { harness.tabs.activeSpaceID == home.id && harness.tabs.activeTab === controller.tab }
    #expect(harness.tabs.activeSpaceID == home.id)
    #expect(harness.tabs.activeTab === controller.tab)
    #expect(harness.components.windows.isEmpty)
    harness.tabs.stop()
}

@MainActor
@Test(arguments: [NSEvent.ModifierFlags.command, [.command, .capsLock]])
func commandWClosesOnlyItsQuickWindow(modifiers: NSEvent.ModifierFlags) async throws {
    let harness = try await Harness()
    let tabID = try #require(await harness.tabs.openTab(URL(string: "https://main.example/")!))
    await waitFor { harness.tabs.contents.flattened.map(\.id) == [tabID] }
    try #require(harness.tabs.contents.flattened.map(\.id) == [tabID])
    try #require(harness.tabs.activeItemID == tabID)
    let first = try #require(harness.components.open(URL(string: "https://first.example/")!))
    let second = try #require(harness.components.open(URL(string: "https://second.example/")!))
    let window = try #require(first.window)
    let characters = modifiers.contains(.capsLock) ? "W" : "w"
    let event = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 13))

    #expect(window.performKeyEquivalent(with: event), "the main menu's Close Tab must not see it")
    #expect(harness.components.windows.count == 1)
    #expect(harness.components.windows.first === second)
    #expect((first.tab as? FakeTab)?.isClosed == true)
    #expect(harness.tabs.activeItemID == tabID)
    #expect(harness.tabs.liveTab(for: tabID) != nil)
    #expect(harness.tabs.contents.flattened.contains { $0.id == tabID })

    second.window?.close()
    harness.tabs.stop()
}

@MainActor
@Test func crossSiteLinksInPinnedTabsOpenInPeek() async throws {
    let harness = try await Harness()
    let gmailID = try #require(await harness.tabs.openTab(URL(string: "https://mail.google.com/")!))
    try await harness.store.pin(gmailID)
    await waitFor { harness.tabs.item(gmailID)?.section == .pinned }
    let gmail = try #require(harness.tabs.liveTab(for: gmailID) as? FakeTab)

    #expect(gmail.simulateNavigation(to: URL(string: "https://mail.google.com/inbox")!) == .allow)
    #expect(gmail.simulateNavigation(to: URL(string: "https://news.example/story")!) == .cancel)
    let peek = try #require(harness.components.peek)
    #expect(peek.tab.state.url?.host() == "news.example")
    #expect(harness.tabs.contents.flattened.count == 1)

    // "Open as Tab" moves it into the space.
    harness.components.closePeek(adopting: true)
    #expect(harness.components.peek == nil)
    await waitFor { harness.tabs.contents.flattened.count == 2 }
    #expect(harness.tabs.contents.flattened.contains { $0.currentURL?.contains("news.example") == true })

    // Today tabs navigate normally; Peek can be turned off.
    let todayID = try #require(await harness.tabs.openTab(URL(string: "https://today.example/")!))
    let today = try #require(harness.tabs.liveTab(for: todayID) as? FakeTab)
    #expect(today.simulateNavigation(to: URL(string: "https://elsewhere.example/")!) == .allow)
    harness.components.setPeekEnabled(false)
    await harness.tabs.activate(gmailID)
    #expect(gmail.simulateNavigation(to: URL(string: "https://news.example/other")!) == .allow)
    harness.tabs.stop()
}

@Test func googleRedirectsCountAsTheSiteTheyLeadTo() {
    let gmail = URL(string: "https://mail.google.com/mail/u/0")
    func peeks(_ link: String) -> Bool {
        PeekPolicy.shouldPeek(from: gmail, to: URL(string: link)!, userGesture: true, isRedirect: false,
                              isPinnedOrFavorite: true)
    }
    #expect(peeks("https://www.google.com/url?q=https://news.example/story%3Fa%3D1&source=gmail"))
    #expect(peeks("https://www.google.com/url?sa=t&url=https%3A%2F%2Fnews.example%2F"))
    #expect(!peeks("https://www.google.com/url?q=https://docs.google.com/document/1"))
    #expect(!peeks("https://www.google.com/url?q="))
    #expect(!peeks("https://www.google.com/url"))
    #expect(!peeks("https://www.google.com/url?q=mailto:a@b.c"))
    #expect(!peeks("https://www.google.com/search?q=https://news.example/"))
}

@Test func newTabClicksPeekByDisposition() {
    let page = URL(string: "https://app.example/")
    let sameSite = URL(string: "https://app.example/next")!
    let other = URL(string: "https://news.example.org/")!
    func peeks(_ url: URL, _ disposition: NewTabDisposition, pinned: Bool) -> Bool {
        PeekPolicy.shouldPeekNewTab(from: page, to: url, disposition: disposition, isPinnedOrFavorite: pinned)
    }
    #expect(peeks(other, .foreground, pinned: true))
    #expect(!peeks(sameSite, .foreground, pinned: true))
    #expect(!peeks(other, .foreground, pinned: false))
    #expect(peeks(sameSite, .newWindow, pinned: false), "⇧-click peeks at any link")
    #expect(!peeks(URL(string: "mailto:a@b.c")!, .newWindow, pinned: true))
    #expect(!peeks(other, .background, pinned: true))
}

@MainActor
@Test func newTabLinksPeekAndReplaceAnOpenPeek() async throws {
    let harness = try await Harness()
    let pinnedID = try #require(await harness.tabs.openTab(URL(string: "https://app.example/")!))
    try await harness.store.pin(pinnedID)
    await waitFor { harness.tabs.item(pinnedID)?.section == .pinned }
    let pinned = try #require(harness.tabs.liveTab(for: pinnedID) as? FakeTab)

    pinned.simulateNewTab(URL(string: "https://one.example/")!)
    await waitFor { harness.components.peek != nil }
    let first = try #require(harness.components.peek)
    #expect(first.tab.state.url?.host() == "one.example")
    #expect(harness.tabs.contents.flattened.count == 1, "no tab is added")

    #expect(pinned.simulateNavigation(to: URL(string: "https://two.example/")!) == .cancel)
    let second = try #require(harness.components.peek)
    #expect(second !== first)
    #expect(second.tab.state.url?.host() == "two.example")
    #expect((first.tab as? FakeTab)?.isClosed == true)

    // Without a click, or with a background disposition, a tab opens.
    pinned.simulateNewTab(URL(string: "https://background.example/")!, disposition: .background)
    await waitFor { harness.tabs.contents.flattened.count == 2 }
    #expect(harness.tabs.contents.flattened.count == 2)
    #expect(harness.components.peek === second, "a background tab leaves the Peek open")
    pinned.simulateNewTab(URL(string: "https://scripted.example/")!, userGesture: false)
    await waitFor { harness.tabs.contents.flattened.count == 3 && harness.components.peek == nil }
    #expect(harness.tabs.contents.flattened.count == 3)
    #expect(harness.components.peek == nil, "the new foreground tab hid the opener")
    harness.tabs.stop()
}

@MainActor
@Test func shiftClickPeeksFromTodayTabsUntilTheTabChanges() async throws {
    let harness = try await Harness()
    let otherID = try #require(await harness.tabs.openTab(URL(string: "https://other.example/")!))
    let todayID = try #require(await harness.tabs.openTab(URL(string: "https://today.example/")!))
    let today = try #require(harness.tabs.liveTab(for: todayID) as? FakeTab)
    let link = URL(string: "https://today.example/next")!

    today.simulateNewTab(link, disposition: .newWindow)
    await waitFor { harness.components.peek != nil }
    let peek = try #require(harness.components.peek)
    await harness.tabs.activate(otherID)
    await waitFor { harness.components.peek == nil }
    #expect(harness.components.peek == nil, "switching tab closes the Peek")
    #expect((peek.tab as? FakeTab)?.isClosed == true)

    // With Peek off, ⇧-click opens a tab.
    await harness.tabs.activate(todayID)
    harness.components.setPeekEnabled(false)
    today.simulateNewTab(link, disposition: .newWindow)
    await waitFor { harness.tabs.contents.flattened.count == 3 }
    #expect(harness.tabs.contents.flattened.count == 3)
    #expect(harness.components.peek == nil)
    harness.tabs.stop()
}

@MainActor
@Test func favoritesAddedLaterPeek() async throws {
    let harness = try await Harness()
    let tabID = try #require(await harness.tabs.openTab(URL(string: "https://www.favorite.example/")!))
    let tab = try #require(harness.tabs.liveTab(for: tabID) as? FakeTab)
    let link = URL(string: "https://elsewhere.example.org/")!
    #expect(harness.components.decide(tab, NavigationRequest(url: link, isRedirect: false, userGesture: true)) == nil)

    try await harness.store.addFavorite(url: "https://favorite.example/", title: "Favorite")
    await waitFor {
        harness.components.decide(tab, NavigationRequest(url: link, isRedirect: false, userGesture: true)) == .cancel
    }
    #expect(harness.components.peek?.tab.state.url == link)
    harness.tabs.stop()
}
