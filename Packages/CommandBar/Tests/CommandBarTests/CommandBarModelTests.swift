import AppShell
import BrowserCore
@testable import CommandBar
import EngineKit
import Foundation
import Testing

@MainActor
private struct Harness {
    let store: BrowserStore
    let shell: Shell
    let model: CommandBarModel
    var tabs: TabManager { shell.tabManager }
    var closed = 0

    init() async throws {
        store = try BrowserStore.inMemory()
        shell = Shell(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-cb"))
        await shell.tabManager.start()
        let fetcher = SuggestionFetcher(searchTemplate: "https://kagi.com/search?q=%s") { _ in Data() }
        model = CommandBarModel(tabs: shell.tabManager, commands: shell.registry.commands, fetcher: fetcher)
    }
}

@MainActor
@Test func typingThenEnterOpensTheYesterdaySiteInANewTab() async throws {
    let harness = try await Harness()
    let profile = try #require(harness.tabs.activeSpace?.profileID)
    try await harness.store.recordVisit(profile: profile, url: "https://news.ycombinator.com/", title: "Hacker News",
                                        at: Date().addingTimeInterval(-86400))
    await harness.model.prepare(.newTab)
    harness.model.query = "news.y"
    #expect(harness.model.selectedResult?.kind == .open(URL(string: "https://news.ycombinator.com/")!),
            "a site in history autofills ahead of search")
    await harness.model.activateSelection()
    #expect(harness.tabs.activeTab?.state.url?.absoluteString == "https://news.ycombinator.com/")
    let today = try await harness.store.contents(of: #require(harness.tabs.activeSpaceID)).today
    #expect(today.count == 1)
    harness.tabs.stop()
}

@MainActor
@Test func currentTabModeLoadsInPlaceAndCommandEnterOpensInBackground() async throws {
    let harness = try await Harness()
    let first = try #require(await harness.tabs.openTab(URL(string: "https://a.test/")!))
    await harness.model.prepare(.currentTab)
    #expect(harness.model.query == "https://a.test/", "prefilled with the current URL")

    harness.model.query = "b.test"
    await harness.model.activateSelection()
    #expect(harness.tabs.activeItemID == first)
    #expect(harness.tabs.activeTab?.state.url?.host() == "b.test")

    await harness.model.prepare(.newTab)
    harness.model.query = "c.test"
    await harness.model.activateSelection(background: true)
    #expect(harness.tabs.activeItemID == first, "background tab keeps focus")
    let today = try await harness.store.contents(of: #require(harness.tabs.activeSpaceID)).today
    #expect(today.count == 2)
    harness.tabs.stop()
}

@MainActor
@Test func switchToTabWorksAcrossSpaces() async throws {
    let harness = try await Harness()
    let homeTab = try #require(await harness.tabs.openTab(URL(string: "https://docs.swift.org/")!))
    let work = try await harness.store.createSpace(name: "Work")
    await harness.tabs.switchToSpace(work.id)
    await harness.model.prepare(.newTab)
    harness.model.query = "docs"
    let row = try #require(harness.model.results.first { $0.kind == .switchToTab(homeTab) })
    #expect(row.subtitle.contains("Home"))
    await harness.model.activate(row)
    #expect(harness.tabs.activeSpaceID != work.id)
    #expect(harness.tabs.activeItemID == homeTab)
    harness.tabs.stop()
}

@MainActor
@Test func commandsRunFromTheBar() async throws {
    let harness = try await Harness()
    var ran = false
    harness.shell.registry.commands.register(Command(id: "test.thing", title: "Do The Thing") { ran = true })
    await harness.model.prepare(.newTab)
    harness.model.query = "do the"
    let row = try #require(harness.model.results.first { $0.kind == .command("test.thing") })
    var closed = false
    harness.model.onClose = { closed = true }
    await harness.model.activate(row)
    #expect(ran)
    #expect(closed)
    harness.tabs.stop()
}

@MainActor
@Test func arrowsMoveAndTabAutocompletes() async throws {
    let harness = try await Harness()
    let profile = try #require(harness.tabs.activeSpace?.profileID)
    try await harness.store.recordVisit(profile: profile, url: "https://github.com/insacc", title: "insacc", at: Date())
    await harness.model.prepare(.newTab)
    harness.model.query = "git"
    #expect(harness.model.selection == 0)
    harness.model.moveSelection(1)
    #expect(harness.model.selection == 1)
    harness.model.moveSelection(-2)
    #expect(harness.model.selection == harness.model.results.count - 1, "wraps around")
    harness.model.selection = 0
    harness.model.autocomplete()
    #expect(harness.model.query == "github.com", "the site's root, not the page under it")
    harness.tabs.stop()
}

@MainActor
@Test func rightArrowAcceptsTheHighlightedURLAndEnterOpensExactlyIt() async throws {
    let harness = try await Harness()
    let profile = try #require(harness.tabs.activeSpace?.profileID)
    for _ in 0..<5 {
        try await harness.store.recordVisit(profile: profile, url: "https://github.com/insacc", title: "insacc", at: Date())
    }
    try await harness.store.recordVisit(profile: profile, url: "http://www.github.com/", title: "GitHub",
                                        at: Date().addingTimeInterval(-5 * 86400))
    let model = harness.model
    await model.prepare(.newTab)
    model.query = "git"
    let short = URL(string: "http://www.github.com/")!
    #expect(model.results.first?.kind == .open(short), "the site's root, with the scheme and host it was visited at")
    model.selection = try #require(model.results.firstIndex { $0.kind == .history(URL(string: "https://github.com/insacc")!) })
    #expect(model.autocomplete())
    #expect(model.query == "github.com/insacc", "Tab still completes any highlighted page")
    model.query = "git"
    model.selection = 0

    #expect(!model.acceptWithRightArrow(selectedRange: NSRange(location: 1, length: 0), textLength: 3), "caret inside")
    #expect(!model.acceptWithRightArrow(selectedRange: NSRange(location: 1, length: 2), textLength: 3), "part selected")
    #expect(model.query == "git")

    #expect(model.acceptWithRightArrow(selectedRange: NSRange(location: 3, length: 0), textLength: 3))
    #expect(model.query == "github.com")
    #expect(model.selection == 0)
    #expect(model.selectedResult?.kind == .open(short))
    model.rebuild(keepingSelection: true)
    #expect(model.selectedResult?.kind == .open(short), "survives suggestions arriving")
    #expect(!model.acceptWithRightArrow(selectedRange: NSRange(location: 10, length: 0), textLength: 10), "already there")

    model.query = "github.com/"
    #expect(model.selectedResult?.kind != .open(short), "editing resumes normal ranking")
    model.query = "git"
    model.selection = 0
    #expect(model.autocomplete())
    await model.activateSelection()
    #expect(harness.tabs.activeTab?.state.url == short)
    harness.tabs.stop()
}

@MainActor
@Test func rightArrowOnlyDeselectsThePrefilledURLUntilAnotherRowIsHighlighted() async throws {
    let harness = try await Harness()
    _ = try #require(await harness.tabs.openTab(URL(string: "https://a.test/page")!))
    _ = try #require(await harness.tabs.openTab(URL(string: "https://a.test/")!))
    let model = harness.model
    await model.prepare(.currentTab)
    let length = model.query.utf16.count
    let all = NSRange(location: 0, length: length)
    #expect(!model.acceptWithRightArrow(selectedRange: all, textLength: length))
    #expect(!model.acceptWithRightArrow(selectedRange: NSRange(location: length, length: 0), textLength: length))
    #expect(model.query == "https://a.test/", "the scheme is not stripped")

    model.query = "a.test"
    model.selection = try #require(model.results.firstIndex { $0.group == .tabs && $0.address == "https://a.test/page" })
    #expect(model.acceptWithRightArrow(selectedRange: NSRange(location: 0, length: 6), textLength: 6))
    #expect(model.query == "a.test/page")
    harness.tabs.stop()
}

@MainActor
@Test func rightArrowInTheEmptyFieldAcceptsTheRecentTab() async throws {
    let harness = try await Harness()
    _ = try #require(await harness.tabs.openTab(URL(string: "https://a.test/")!))
    await harness.model.prepare(.newTab)
    #expect(harness.model.acceptWithRightArrow(selectedRange: NSRange(location: 0, length: 0), textLength: 0))
    #expect(harness.model.query == "a.test")
    harness.tabs.stop()
}

@Test func onlyRowsStandingForAWebPageHaveAnAddress() {
    func row(completion: String? = nil, pageURL: String? = nil) -> CommandBarResult {
        CommandBarResult(id: "row", kind: .provided("x/y"), group: .provided, title: "", subtitle: "", icon: "", score: 0,
                         completion: completion, pageURL: pageURL)
    }
    #expect(row(pageURL: "https://archived.test/").address == "https://archived.test/")
    #expect(row(completion: "https://a.test/", pageURL: "https://b.test/").address == "https://a.test/")
    #expect(row(pageURL: "https://a.test/ is a note").address == nil)
    #expect(row(pageURL: "Groceries").address == nil)
    #expect(row(pageURL: "note:groceries").address == nil)
    #expect(row().address == nil)
}

@MainActor
@Test func reopenClosedTabRestoresTheLastOne() async throws {
    let harness = try await Harness()
    let registry = harness.shell.registry
    registry.install(CommandBarFeature())
    let id = try #require(await harness.tabs.openTab(URL(string: "https://closed.test/")!))
    await harness.tabs.close(id)
    #expect(harness.tabs.contents.today.isEmpty || harness.tabs.activeItemID == nil)
    #expect(registry.commands.perform("tab.reopen"))
    for _ in 0..<50 where harness.tabs.activeTab == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(harness.tabs.activeTab?.state.url?.host() == "closed.test")
    harness.tabs.stop()
}

@MainActor
@Test func reopenGoesBackToTheTabsSpaceAndSkipsAutoArchived() async throws {
    let harness = try await Harness()
    let home = try #require(harness.tabs.activeSpaceID)
    let other = try await harness.store.createSpace(name: "Other")
    let id = try #require(await harness.tabs.openTab(URL(string: "https://closed.test/")!))
    await harness.tabs.close(id)
    let idle = try #require(await harness.tabs.openTab(URL(string: "https://idle.test/")!, activate: false))
    await harness.tabs.archive(idle, reason: .auto)
    await harness.tabs.switchToSpace(other.id)
    await CommandBarPresenter.reopenClosedTab(harness.tabs)
    #expect(harness.tabs.activeSpaceID == home)
    #expect(harness.tabs.activeTab?.state.url?.host() == "closed.test")
    harness.tabs.stop()
}

@MainActor
@Test func providersAddResultsUnderTheirHeading() async throws {
    let harness = try await Harness()
    var opened: [String] = []
    let providers = CommandBarProviderRegistry()
    providers.register(CommandBarProvider(id: "archive", title: "Archived", limit: 2) {
        ["one", "two", "three"].map { name in
            CommandBarItem(id: name, title: "Gizmo \(name)", icon: "archivebox", url: "https://\(name).gizmo.test/") {
                opened.append(name)
            }
        }
    })
    let model = CommandBarModel(tabs: harness.tabs, commands: harness.shell.registry.commands, providers: providers,
                                fetcher: SuggestionFetcher(searchTemplate: "https://kagi.com/search?q=%s") { _ in Data() })
    await model.prepare(.newTab)
    model.query = "gizmo"
    let provided = model.results.filter { $0.group == .provided }
    #expect(provided.count == 2, "limited")
    #expect(provided.allSatisfy { $0.heading == "Archived" })
    await model.activate(try #require(provided.first))
    #expect(opened.count == 1)
    model.query = "nothing-matches-xyz"
    #expect(!model.results.contains { $0.group == .provided })
    harness.tabs.stop()
}

@MainActor
@Test func historyGroupsByDayAndClearsRanges() async throws {
    let harness = try await Harness()
    let profile = try #require(harness.tabs.activeSpace?.profileID)
    let now = Date()
    try await harness.store.recordVisit(profile: profile, url: "https://old.test/", title: "Old",
                                        at: now.addingTimeInterval(-3 * 86400))
    try await harness.store.recordVisit(profile: profile, url: "https://recent.test/", title: "Recent",
                                        at: now.addingTimeInterval(-600))
    let model = HistoryModel(tabs: harness.tabs)
    await model.reload()
    #expect(model.days.count == 2)
    #expect(model.days.first?.entries.first?.title == "Recent")

    model.query = "old"
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.days.flatMap(\.entries).map(\.title) == ["Old"])

    model.query = ""
    try await Task.sleep(for: .milliseconds(100))
    await model.clear(.lastHour)
    #expect(model.days.flatMap(\.entries).map(\.title) == ["Old"])
    let old = try #require(model.days.first?.entries.first)
    await model.delete(old)
    #expect(model.days.isEmpty)
    harness.tabs.stop()
}
