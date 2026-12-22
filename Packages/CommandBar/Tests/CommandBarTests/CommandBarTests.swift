import AppShell
import BrowserCore
@testable import CommandBar
import Foundation
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(CommandBarFeature())
    #expect(registry.installedFeatureIDs == [CommandBarFeature.id])
    for id in ["tab.new", "address.focus", "tab.reopen", "history.show"] {
        #expect(registry.commands.command(id) != nil, "\(id)")
    }
    #expect(registry.commands.command("tab.reopen")?.shortcut == KeyboardShortcut("t", modifiers: [.command, .shift]))
    #expect(registry.shortcuts.conflicts.isEmpty)
    let sidebar = registry.commands.command("commandbar.location.sidebar")
    #expect(sidebar != nil)
    #expect(sidebar?.menu == nil && sidebar?.shortcut == nil, "the sidebar's click only: no menu item, no shortcut")
}

// MARK: Anchored placement

/// The card's top-left corner sits on the URL bar's; the panel adds the shadow margins.
@MainActor
@Test func anchoredPlacementPutsTheCardOnTheURLBar() throws {
    let urlBar = CGRect(x: 10, y: 44, width: 220, height: 30)
    let placement = try #require(CommandBarPresenter.anchoredPlacement(over: urlBar,
                                                                       contentSize: CGSize(width: 1400, height: 900)))
    #expect(placement.layout == .anchored(cardWidth: CommandBarLayout.anchoredWidth, maxHeight: CommandBarView.maxHeight))
    #expect(placement.frame.minX + CommandBarLayout.horizontalMargin == urlBar.minX)
    #expect(placement.frame.minY + CommandBarLayout.topMargin == urlBar.minY)
    #expect(placement.frame.width == CommandBarLayout.anchoredWidth + 2 * CommandBarLayout.horizontalMargin)
    #expect(placement.frame.height
        == CommandBarView.maxHeight + CommandBarLayout.topMargin + CommandBarLayout.bottomMargin)
}

@MainActor
@Test func anchoredPlacementShrinksToANarrowWindowOrGivesUp() throws {
    let urlBar = CGRect(x: 10, y: 44, width: 220, height: 30)
    let narrow = try #require(CommandBarPresenter.anchoredPlacement(over: urlBar,
                                                                    contentSize: CGSize(width: 400, height: 300)))
    #expect(narrow.layout == .anchored(cardWidth: 400 - 10 - CommandBarLayout.windowGap,
                                       maxHeight: 300 - 44 - CommandBarLayout.windowGap))
    #expect(CommandBarPresenter.anchoredPlacement(over: urlBar, contentSize: CGSize(width: 230, height: 900)) == nil,
            "narrower than the URL bar")
    #expect(CommandBarPresenter.anchoredPlacement(over: urlBar, contentSize: CGSize(width: 1400, height: 160)) == nil,
            "too little room below the bar")
}

// MARK: Ranking

@Test func matchQualityOrdersPrefixWordFuzzy() {
    #expect(Ranking.match("git", in: "github.com") == .prefix)
    #expect(Ranking.match("comb", in: "news.ycombinator.com") == .word)
    #expect(Ranking.match("ycomb", in: "news.ycombinator.com") == .word)
    #expect(Ranking.match("hckrnws", in: "Hacker News") == .fuzzy)
    #expect(Ranking.match("xyz", in: "github.com") == nil)
    #expect(Ranking.match("", in: "github.com") == nil)
    #expect(Ranking.match("GIT", in: "GitHub") == .prefix)
    #expect(MatchQuality.prefix > .word && MatchQuality.word > .fuzzy)
}

@Test func typedFormDropsSchemeWwwAndSlash() {
    #expect(Ranking.typedForm(of: "https://www.github.com/") == "github.com")
    #expect(Ranking.typedForm(of: "http://example.com/a/") == "example.com/a")
    #expect(Ranking.typedForm(of: "file:///tmp/x") == "file:///tmp/x")
}

@Test func addressMatchesBeatTitleMatchesAndRecencyBreaksTies() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let onURL = Ranking.pageMatch("git", url: "https://github.com", title: "Code")
    let onTitle = Ranking.pageMatch("git", url: "https://example.com", title: "Git tips")
    #expect(onURL?.onURL == true && onTitle?.onURL == false)
    let urlScore = Ranking.score(.prefix, onURL: true, now: now)
    let titleScore = Ranking.score(.prefix, onURL: false, now: now)
    #expect(urlScore > titleScore)

    let yesterday = Ranking.score(.word, onURL: true, visitCount: 3, lastVisit: now.addingTimeInterval(-86400), now: now)
    let lastMonth = Ranking.score(.word, onURL: true, visitCount: 3, lastVisit: now.addingTimeInterval(-30 * 86400),
                                  now: now)
    let frequent = Ranking.score(.word, onURL: true, visitCount: 40, lastVisit: now.addingTimeInterval(-30 * 86400),
                                 now: now)
    #expect(yesterday > lastMonth)
    #expect(frequent > lastMonth)
    #expect(Ranking.score(.prefix, onURL: false, now: now) > yesterday, "match quality dominates")
}

// MARK: Result building

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func entry(_ url: String, _ title: String, daysAgo: Double, visits: Int = 1) -> HistoryEntry {
    HistoryEntry(profileID: ProfileID("p"), url: url, title: title, visitedAt: now.addingTimeInterval(-daysAgo * 86400),
                 visitCount: visits)
}

/// Like Arc, the current space's tabs come before other spaces' tabs, typed or not.
@Test func currentSpaceTabsRankFirst() {
    var pool = CandidatePool()
    pool.tabs = [
        .init(id: SidebarItemID("other"), title: "Docs — Work", url: "https://docs.example/work", spaceName: "Work",
              isPinned: false, isOpen: true, lastActive: now),
        .init(id: SidebarItemID("here"), title: "Docs — Home", url: "https://docs.example/home", spaceName: "Home",
              isPinned: false, isOpen: true, lastActive: now.addingTimeInterval(-5 * 86400), inCurrentSpace: true),
    ]
    let typed = ResultBuilder.results(for: "docs", pool: pool, now: now).filter { $0.group == .tabs }
    #expect(typed.map(\.id) == ["tab:here", "tab:other"])
    let recent = ResultBuilder.results(for: "", pool: pool, now: now)
    #expect(recent.map(\.id) == ["tab:here", "tab:other"])
}

private var pool: CandidatePool {
    var pool = CandidatePool()
    pool.history = [
        entry("https://news.ycombinator.com/", "Hacker News", daysAgo: 1, visits: 4),
        entry("https://www.nytimes.com/", "The New York Times", daysAgo: 20, visits: 2),
        entry("https://example.com/news", "Example news page", daysAgo: 0.2),
    ]
    pool.tabs = [
        .init(id: SidebarItemID("t1"), title: "Swift Forums", url: "https://forums.swift.org/", spaceName: "Home",
              isPinned: false, isOpen: true, lastActive: now),
        .init(id: SidebarItemID("t2"), title: "Mail", url: "https://mail.example.com/", spaceName: "Work",
              isPinned: true, isOpen: false, lastActive: now),
    ]
    pool.favorites = [Favorite(url: "https://github.com/", title: "GitHub", sortKey: "a")]
    pool.commands = [.init(id: "sidebar.toggle", title: "Toggle Sidebar", keywords: ["hide"], shortcut: "⌘S")]
    return pool
}

/// Firefox's (and Zen's) origin autofill: a half-typed host of a site visited at least as much
/// as the median site goes first, ahead of search, and is not listed again under History.
@Test func aFrequentSiteLeadsTheSearchRow() throws {
    let results = ResultBuilder.results(for: "news", pool: pool, now: now)
    #expect(results.prefix(2).map(\.id) == ["top", "search"])
    let top = try #require(results.first)
    #expect(top.kind == .open(URL(string: "https://news.ycombinator.com/")!))
    #expect(top.title == "news.ycombinator.com")
    #expect(top.subtitle == "Hacker News")
    #expect(top.completion == "https://news.ycombinator.com/")
    #expect(results[1].title == "Search \u{201C}news\u{201D} with Google")
    #expect(!results.contains { $0.kind == .history(URL(string: "https://news.ycombinator.com/")!) })
}

/// A site visited less than the median site leaves search first; its address row follows.
@Test func aRareSiteFollowsTheSearchRow() {
    var rare = CandidatePool()
    rare.history = [
        entry("https://news.ycombinator.com/", "Hacker News", daysAgo: 200),
        entry("https://github.com/", "GitHub", daysAgo: 0.5, visits: 30),
        entry("https://mail.example.com/", "Mail", daysAgo: 1, visits: 20),
        entry("https://docs.example.com/", "Docs", daysAgo: 2, visits: 10),
    ]
    let results = ResultBuilder.results(for: "news", pool: rare, now: now)
    #expect(results.prefix(2).map(\.id) == ["search", "top"])
    #expect(results[1].kind == .open(URL(string: "https://news.ycombinator.com/")!))
    #expect(ResultBuilder.results(for: "gi", pool: rare, now: now).first?.kind
        == .open(URL(string: "https://github.com/")!))
}

/// Favorites and pinned tabs stand in for Firefox's bookmarks: they autofill without visits.
@Test func favoritesAndPinnedTabsAutofillWithoutVisits() {
    var marked = CandidatePool()
    marked.history = (0..<6).map { entry("https://site\($0).test/", "Site \($0)", daysAgo: 0.5, visits: 50) }
    marked.favorites = [Favorite(url: "https://kagi.com/", title: "Kagi", sortKey: "a")]
    marked.tabs = [
        .init(id: SidebarItemID("p"), title: "Linear", url: "https://linear.app/team/inbox", spaceName: "Work",
              isPinned: true, isOpen: false, lastActive: nil),
    ]
    #expect(ResultBuilder.results(for: "kag", pool: marked, now: now).first?.kind == .open(URL(string: "https://kagi.com/")!))
    #expect(ResultBuilder.results(for: "lin", pool: marked, now: now).first?.kind == .open(URL(string: "https://linear.app/")!),
            "the site's root, not the pinned page")
}

/// Only a single host-like token autofills: words, paths and hosts typed in full do not.
@Test func onlyAHalfTypedHostAutofills() {
    for query in ["news y", "news ", "news/", "news?q", "hacker"] {
        #expect(SiteAutofill.site(for: query, pool: pool, now: now) == nil, "\(query)")
    }
    #expect(SiteAutofill.site(for: "news.ycombinator.com", pool: pool, now: now) == nil, "the typed-address row's")
    #expect(ResultBuilder.results(for: "news ", pool: pool, now: now).first?.kind == .search("news"),
            "a trailing space keeps search first")
    for query in ["news", " news", "NEWS.Y", "https://news", "www.news"] {
        #expect(SiteAutofill.site(for: query, pool: pool, now: now)?.host == "news.ycombinator.com", "\(query)")
    }
}

@Test func autofillThresholdIsTheMedianSite() {
    #expect(SiteAutofill.visitWeight(daysAgo: 1) == 100)
    #expect(SiteAutofill.visitWeight(daysAgo: 10) == 70)
    #expect(SiteAutofill.visitWeight(daysAgo: 200) == 10)
    var pool = CandidatePool()
    pool.history = [10, 20, 30, 40].map { entry("https://s\($0).test/", "S", daysAgo: 1, visits: $0) }
    #expect(SiteAutofill.Index(pool: pool, now: now).threshold == 2000)
    pool.history.removeLast()
    #expect(SiteAutofill.Index(pool: pool, now: now).threshold == 2000)
    #expect(SiteAutofill.Index(pool: CandidatePool(), now: now).threshold == .infinity)
}

/// Page results carry their page (and favicon when known) so rows show the site's
/// icon; searches, suggestions, commands and a typed address keep their symbols.
@Test func pageResultsCarryTheirSiteForItsFavicon() {
    var pool = pool
    pool.tabs[0].faviconURL = "https://forums.swift.org/icon.png"
    pool.favorites[0].faviconURL = "https://github.com/favicon.svg"
    let tab = ResultBuilder.results(for: "swift", pool: pool, now: now).first { $0.group == .tabs }
    #expect(tab?.pageURL == "https://forums.swift.org/")
    #expect(tab?.faviconURL == "https://forums.swift.org/icon.png")
    let favorite = ResultBuilder.results(for: "git", pool: pool, now: now).first { $0.group == .pinned }
    #expect(favorite?.faviconURL == "https://github.com/favicon.svg")
    let news = ResultBuilder.results(for: "news", pool: pool, now: now)
    #expect(news.first { $0.id == "top" }?.pageURL == "https://news.ycombinator.com/", "the autocompleted row shows its site")
    #expect(news.filter { $0.group == .history }.allSatisfy { $0.pageURL != nil })
    #expect(ResultBuilder.results(for: "toggle", pool: pool, now: now).filter { $0.group == .commands }
        .allSatisfy { $0.pageURL == nil })
    let typed = ResultBuilder.results(for: "unknown-site.dev", pool: pool, now: now).first
    #expect(typed?.title == "Go to unknown-site.dev")
    #expect(typed?.pageURL == nil, "no favicon fetches for half-typed hosts")
}

@Test func openTabsOfferSwitchToTabAcrossSpaces() {
    let results = ResultBuilder.results(for: "swift", pool: pool, now: now)
    #expect(results.contains { $0.kind == .switchToTab(SidebarItemID("t1")) && $0.group == .tabs })
    let mail = ResultBuilder.results(for: "mail", pool: pool, now: now)
    #expect(mail.contains { $0.kind == .pinned(SidebarItemID("t2")) && $0.group == .pinned })
    #expect(mail.first { $0.group == .pinned }?.subtitle.contains("Work") == true)
}

@Test func groupsComeInOrderWithCommandsAndSuggestions() {
    let results = ResultBuilder.results(for: "t", pool: pool, suggestions: ["t shirts", "tides"], now: now)
    let groups = results.map(\.group)
    #expect(groups == groups.sorted(), "groups never interleave")
    #expect(results.contains { $0.kind == .command("sidebar.toggle") })
    #expect(results.filter { $0.group == .suggestions }.map(\.title) == ["t shirts", "tides"])

    let hide = ResultBuilder.results(for: "hide", pool: pool, now: now)
    #expect(hide.contains { $0.kind == .command("sidebar.toggle") }, "keywords match")
}

@Test func topRowFallsBackToGoOrSearch() {
    let domain = ResultBuilder.results(for: "kagi.com", pool: CandidatePool(), now: now)
    #expect(domain.map(\.kind) == [.open(URL(string: "https://kagi.com")!), .search("kagi.com")])
    let words = ResultBuilder.results(for: "best pizza", pool: CandidatePool(), now: now)
    #expect(words.map(\.kind) == [.search("best pizza")])
    #expect(words.first?.title == "Search \u{201C}best pizza\u{201D} with Google")
}

@Test func searchRowNamesTheConfiguredEngine() {
    let titles = [
        "https://www.google.com.tr/search?q=%s": "Search \u{201C}x\u{201D} with Google",
        "https://duckduckgo.com/?q=%s": "Search \u{201C}x\u{201D} with DuckDuckGo",
        "https://www.bing.com/search?q=%s": "Search \u{201C}x\u{201D} with Bing",
        "https://kagi.com/search?q=%s": "Search \u{201C}x\u{201D} with Kagi",
        "https://search.example/?q=%s": "Search for \u{201C}x\u{201D}",
    ]
    for (template, title) in titles {
        let results = ResultBuilder.results(for: "x", pool: CandidatePool(), searchTemplate: template, now: now)
        #expect(results.first?.title == title, "\(template)")
    }
}

@Test func addressPrefixIgnoresSchemeWwwSlashAndCase() {
    for query in ["git", "https://git", "www.git", "GIT", "github.com/"] {
        #expect(Ranking.isAddressPrefix(query, of: "https://github.com/"), "\(query)")
    }
    #expect(!Ranking.isAddressPrefix("hub", of: "https://github.com/"))
    #expect(!Ranking.isAddressPrefix("news y", of: "https://news.ycombinator.com/"))
    #expect(!Ranking.isAddressPrefix("  ", of: "https://github.com/"))
}

/// Only an address that starts with what was typed gets an address row;
/// title, mid-address and fuzzy matches stay in their groups.
@Test func onlyAnAddressStartingWithTheQueryGetsAnAddressRow() {
    for query in ["hacker", "ycombinator", "combinator"] {
        let results = ResultBuilder.results(for: query, pool: pool, now: now)
        #expect(results.first?.kind == .search(query), "\(query)")
        #expect(results.filter { $0.group == .top }.count == 1, "\(query)")
        #expect(results.contains { $0.group == .history && $0.pageURL == "https://news.ycombinator.com/" }, "\(query)")
    }
    for query in ["https://git", "www.git", "GIT", "github.com/"] {
        let top = ResultBuilder.results(for: query, pool: pool, now: now).first { $0.id == "top" }
        #expect(top?.kind == .open(URL(string: "https://github.com/")!), "\(query)")
    }
    let news = ResultBuilder.results(for: "news", pool: pool, now: now).first { $0.id == "top" }
    #expect(news?.title == "news.ycombinator.com")

    var pizza = CandidatePool()
    pizza.history = [entry("https://food.example/menu", "Best pizza in town", daysAgo: 0.1, visits: 30)]
    #expect(ResultBuilder.results(for: "pizza", pool: pizza, now: now).filter { $0.group == .top }.map(\.kind)
        == [.search("pizza")])
}

/// A typed address on a known host opens exactly what was typed, never a deeper page under it.
@Test func aCompleteTypedAddressIsNotTakenOverByADeeperPage() {
    var deep = CandidatePool()
    deep.history = [
        entry("https://github.com/apple/swift", "Swift", daysAgo: 0.1, visits: 50),
        entry("https://github.com/", "GitHub", daysAgo: 30),
        entry("https://example.com/a?x=1&y=2", "A", daysAgo: 0.1, visits: 50),
    ]
    let expected = [
        "github.com": "https://github.com/",
        "https://github.com": "https://github.com/",
        "https://github.com/apple": "https://github.com/apple",
        "https://example.com/a?x=1": "https://example.com/a?x=1",
    ]
    for (query, address) in expected {
        let top = ResultBuilder.results(for: query, pool: deep, now: now).first
        #expect(top?.kind == .open(URL(string: address)!), "\(query)")
    }
    deep.history.removeAll { $0.url == "https://github.com/" }
    let onlyDeep = ResultBuilder.results(for: "github.com", pool: deep, now: now).first
    #expect(onlyDeep?.kind == .open(URL(string: "https://github.com")!))
    #expect(ResultBuilder.results(for: "https://git", pool: deep, now: now).first?.kind
        == .open(URL(string: "https://github.com/")!), "a half-typed host autofills the site's root")
}

@Test func historyAlreadyShownAsATabIsNotRepeated() {
    var custom = pool
    custom.history.append(entry("https://forums.swift.org/", "Swift Forums", daysAgo: 1))
    let results = ResultBuilder.results(for: "forums", pool: custom, now: now)
    #expect(results.filter { $0.group == .history }.isEmpty)
    #expect(results.filter { $0.group == .tabs }.count == 1)
}

@Test func emptyQueryListsRecentTabs() {
    let results = ResultBuilder.results(for: "  ", pool: pool, now: now)
    #expect(results.map(\.kind) == [.switchToTab(SidebarItemID("t1"))])
}

@Test func groupsAreCapped() {
    var big = CandidatePool()
    big.history = (0..<20).map { entry("https://site\($0).test/", "Site \($0)", daysAgo: Double($0)) }
    let results = ResultBuilder.results(for: "site", pool: big, now: now)
    #expect(results.filter { $0.group == .history }.count == 6)
}

// MARK: Suggestions

@Test func suggestEndpointsFollowTheSearchEngine() {
    #expect(SuggestEndpoint.url(searchTemplate: "https://www.google.com/search?q=%s", query: "a b")?.absoluteString
        == "https://suggestqueries.google.com/complete/search?client=firefox&q=a%20b")
    #expect(SuggestEndpoint.url(searchTemplate: "https://duckduckgo.com/?q=%s", query: "x")?.host() == "duckduckgo.com")
    #expect(SuggestEndpoint.url(searchTemplate: "https://www.bing.com/search?q=%s", query: "x")?.host() == "api.bing.com")
    #expect(SuggestEndpoint.url(searchTemplate: "https://kagi.com/search?q=%s", query: "x") == nil)
    #expect(SuggestEndpoint.parse(Data(#"["sw",["swift","swiftui"],[],{}]"#.utf8)) == ["swift", "swiftui"])
    #expect(SuggestEndpoint.parse(Data("garbage".utf8)).isEmpty)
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
@Test func suggestionsAreDebouncedAndOnlyTheLastIsDelivered() async {
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }
    let calls = Counter()
    let fetcher = SuggestionFetcher(searchTemplate: "https://www.google.com/search?q=%s") { url in
        calls.increment()
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
        return Data(#"["\#(query ?? "")",["\#(query ?? "") one"]]"#.utf8)
    }
    fetcher.debounce = .milliseconds(40)
    var delivered: [[String]] = []
    for query in ["sw", "swi", "swif"] {
        fetcher.request(query) { delivered.append($0) }
    }
    // Wait for the debounced delivery instead of a fixed sleep: under a busy
    // main actor or machine, 200 ms was not always enough.
    #expect(await eventually { !delivered.isEmpty }, "the last request delivers")
    // Leave room for a stale (uncancelled) request to show up if one ever regresses.
    try? await Task.sleep(for: .milliseconds(100))
    #expect(delivered == [["swif one"]])
    #expect(calls.count == 1)

    fetcher.request("a") { delivered.append($0) }
    #expect(delivered.last == [], "one letter: no request")
}
