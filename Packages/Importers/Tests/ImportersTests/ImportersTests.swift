import AppShell
import BrowserCore
import Foundation
@testable import Importers
import Testing

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(ImportersFeature())
    #expect(registry.installedFeatureIDs == [ImportersFeature.id])
}

@Test func mozLZ4RoundTrips() throws {
    let text = Data(String(repeating: "{\"zen\": \"workspace\"} ", count: 200).utf8)
    let packed = MozLZ4.encode(text)
    #expect(packed.count < text.count)
    #expect(try MozLZ4.decode(packed) == text)
    #expect(throws: MozLZ4.Failure.notMozLZ4) { try MozLZ4.decode(Data("plain json".utf8)) }
}

@Test func colorsAreFoundInEachShape() {
    #expect(ColorSearch.firstHex(in: ["a": ["red": 1.0, "green": 0.5, "blue": 0.0]]) == "#FF8000")
    #expect(ColorSearch.firstHex(in: [["c": [255, 128, 0]]]) == "#FF8000")
    #expect(ColorSearch.firstHex(in: ["x": "#ff8000"]) == "#FF8000")
    #expect(ColorSearch.firstHex(in: ["x": [true, false, true]]) == nil)
}

@Test func arcSidebarBecomesSpacesFoldersAndFavorites() throws {
    let read = try ArcSidebarReader.read(Fixtures.arcSidebar)
    #expect(read.favorites.map(\.url) == ["https://mail.example/", "https://cal.example/"])
    #expect(read.spaces.map(\.name) == ["Work", "Personal"])
    let work = try #require(read.spaces.first)
    #expect(work.icon == "💼")
    #expect(work.colorHex == "#3366FF")
    #expect(work.pinned == [
        .folder(title: "Docs", children: [
            .link(ImportedLink(url: "https://docs.example/a", title: "Roadmap")),
            .folder(title: "Specs", children: [.link(ImportedLink(url: "https://docs.example/spec", title: "Spec"))]),
        ]),
        .link(ImportedLink(url: "https://left.example/", title: "Left")),
        .link(ImportedLink(url: "https://right.example/", title: "Right")),
        .link(ImportedLink(url: "https://tracker.example/", title: "Tracker")),
    ])
    #expect(work.today.map(\.title) == ["News", "Search"], "arc:// pages are skipped")
    #expect(work.pinnedTabCount == 5)
    #expect(work.folderCount == 2)
    #expect(read.spaces[1].pinned.count == 1)
    #expect(try ArcSidebarReader.read(Fixtures.json(["sidebar": [String: Any]()])).spaces.isEmpty, "unknown shapes are empty")
}

@Test func zenSessionBecomesSpacesFoldersAndEssentials() throws {
    let read = try ZenSessionReader.read(Fixtures.zenSessions)
    #expect(read.favorites.map(\.title) == ["Mail", "Chat"])
    #expect(read.spaces.map(\.name) == ["Main", "Side"])
    let main = try #require(read.spaces.first)
    #expect(main.icon == "🏠")
    #expect(main.colorHex == "#FF8000")
    #expect(main.pinned == [
        .folder(title: "Dev", children: [
            .link(ImportedLink(url: "https://ci.example/", title: "CI", faviconURL: "https://ci.example/favicon.ico")),
            .folder(title: "Repos", children: [
                .link(ImportedLink(url: "https://git.example/", title: "Pinned Repo",
                                   faviconURL: "https://git.example/favicon.ico")),
            ]),
        ]),
        .link(ImportedLink(url: "https://wiki.example/", title: "Wiki", faviconURL: "https://wiki.example/favicon.ico")),
        .folder(title: "Later", children: []),
    ])
    #expect(main.today.map(\.title) == ["Article"], "glance tabs are skipped; open tabs use their current page")
    #expect(read.spaces[1].today.map(\.url) == ["https://side.example/"])
}

@Test func zenKeepsEmbeddedIcons() throws {
    func favicon(image: String) throws -> String? {
        let tab: [String: Any] = ["entries": [["url": "https://a.example/"]], "index": 1, "zenEssential": true, "image": image]
        return try ZenSessionReader.read(Fixtures.json(["tabs": [tab]])).favorites.first?.faviconURL
    }
    #expect(try favicon(image: "data:image/png;base64,AAAA") == "data:image/png;base64,AAAA")
    #expect(try favicon(image: "data:text/html,x") == nil)
    #expect(try favicon(image: "chrome://branding/icon.png") == nil)
}

@Test func chromiumBookmarksAndHistory() throws {
    let bookmarks = try ChromiumReader.bookmarks(from: Fixtures.chromeBookmarks)
    #expect(bookmarks == [
        .link(ImportedLink(url: "https://example.com/", title: "Example")),
        .folder(title: "Reading", children: [.link(ImportedLink(url: "https://essay.example/", title: "Essay"))]),
        .folder(title: "Other Bookmarks", children: [.link(ImportedLink(url: "https://other.example/", title: "Other"))]),
    ])
    let folder = try Fixtures.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("History")
    try Fixtures.makeChromeHistory(at: file)
    let history = try ChromiumReader.history(databaseAt: file, limit: 10)
    #expect(history.map(\.url) == ["https://example.com/", "https://older.example/"])
    #expect(history.first?.visitCount == 7)
    #expect(history.first?.visitedAt == Date(timeIntervalSince1970: 1_705_526_400))
}

@Test func firefoxPlacesBookmarksAndHistory() throws {
    let folder = try Fixtures.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("places.sqlite")
    try Fixtures.makePlaces(at: file)
    #expect(try FirefoxPlacesReader.bookmarks(databaseAt: file) == [
        .folder(title: "Work", children: [.link(ImportedLink(url: "https://docs.example/", title: "Docs"))]),
        .link(ImportedLink(url: "https://zen.example/", title: "Zen home")),
    ], "place: queries are skipped, so the empty menu root is dropped")
    let history = try FirefoxPlacesReader.history(databaseAt: file, limit: 10)
    #expect(history.map(\.url) == ["https://zen.example/", "https://docs.example/"])
    #expect(history.first?.visitedAt == Date(timeIntervalSince1970: 1_700_000_000))
}

@Test func sourcesAreFoundUnderTheHomeFolder() throws {
    let home = try Fixtures.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: home) }
    let support = home.appendingPathComponent("Library/Application Support")
    let arc = support.appendingPathComponent("Arc")
    let zen = support.appendingPathComponent("zen/Profiles/ab12cd.Default (release)")
    let chrome = support.appendingPathComponent("Google/Chrome/Default")
    for folder in [arc, zen, chrome, support.appendingPathComponent("Google/Chrome/Crashpad")] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Fixtures.arcSidebar.write(to: arc.appendingPathComponent("StorableSidebar.json"))
    try MozLZ4.encode(Fixtures.zenSessions).write(to: zen.appendingPathComponent("zen-sessions.jsonlz4"))
    try Fixtures.makePlaces(at: zen.appendingPathComponent("places.sqlite"))
    try Fixtures.chromeBookmarks.write(to: chrome.appendingPathComponent("Bookmarks"))

    let sources = BrowserSources(home: home)
    let found = sources.available()
    #expect(found.map(\.kind) == [.arc, .zen, .chrome])
    #expect(found.map(\.title) == ["Arc", "Zen – Default (release)", "Google Chrome"])
    let zenRead = sources.read(found[1])
    #expect(zenRead.spaces.count == 2)
    #expect(zenRead.bookmarkCount == 2)
    #expect(zenRead.history.count == 2)
    #expect(zenRead.warnings.isEmpty)
    #expect(sources.read(found[0]).favorites.count == 2)
    #expect(BrowserSources.kind(ofFolder: zen) == .zen)
    #expect(BrowserSources.kind(ofFolder: home) == nil)
}

/// Acceptance: the import recreates spaces, pinned tabs, folders and favorites;
/// importing again only brings what is new.
@MainActor
@Test func importWritesSpacesAndSyncsAgainWithoutDuplicates() async throws {
    let store = try BrowserStore.inMemory()
    var plan = BrowserImport(kind: .arc)
    let arc = try ArcSidebarReader.read(Fixtures.arcSidebar)
    plan.spaces = arc.spaces
    plan.favorites = arc.favorites
    plan.bookmarks = try ChromiumReader.bookmarks(from: Fixtures.chromeBookmarks)
    plan.history = [ImportedVisit(url: "https://example.com/", title: "Example", visitedAt: Date(), visitCount: 3)]
    let writer = ImportWriter(store: store)

    let first = try await writer.write(plan, choices: ImportChoices.all(plan))
    #expect(first.spacesCreated == 2)
    #expect(first.tabs == 8, "Work: 5 pinned and 2 open; Personal: 1 pinned")
    #expect(first.favorites == 2)
    #expect(first.bookmarks == 3)
    #expect(first.historyAdded == 1)
    // The summary says where each space's tabs went, and which space to show.
    let workResult = try #require(first.spaces.first { $0.name == "Work" })
    #expect(workResult.isNew)
    #expect(workResult.open == 2)
    #expect(workResult.pinned == 5)
    #expect(workResult.description.hasPrefix("Work (new space): "))
    #expect(workResult.description.hasSuffix(", 2 open"))
    #expect(first.spaceToShow == first.spaces.first?.id)

    let spaces = try await store.spaces()
    let work = try #require(spaces.first { $0.name == "Work" })
    #expect(workResult.id == work.id)
    #expect(work.icon == "💼")
    #expect(try await store.setting(ImportWriter.spaceColorsKey, as: [String: String].self)?[work.id.rawValue] == "#3366FF")
    let contents = try await store.contents(of: work.id)
    #expect(contents.pinned.map(\.item.displayTitle) == ["Docs", "Left", "Right", "Tracker", "Arc Bookmarks"])
    let docs = try #require(contents.pinned.first)
    #expect(docs.children.map(\.item.displayTitle) == ["Roadmap", "Specs"])
    #expect(docs.children[1].children.map(\.item.pinnedURL) == ["https://docs.example/spec"])
    #expect(contents.today.map(\.item.currentURL) == ["https://news.example/", "https://search.example/?q=1"])
    #expect(try await store.favorites().map(\.url) == ["https://mail.example/", "https://cal.example/"])

    // Sync: one new pinned tab in Arc; everything else is already here.
    plan.spaces[0].pinned.append(.link(ImportedLink(url: "https://new.example/", title: "New")))
    let second = try await writer.write(plan, choices: ImportChoices.all(plan))
    #expect(second.spacesCreated == 0)
    #expect(second.spacesMerged == 2)
    #expect(second.tabs == 1)
    #expect(second.folders == 0)
    #expect(second.favorites == 0)
    #expect(second.bookmarks == 0)
    #expect(second.historyAdded == 0)
    #expect(second.spaces.map(\.isNew) == [false, false])
    #expect(second.spaceToShow == work.id, "only Work got something new")
    #expect(try await store.spaces().count == spaces.count)
}

/// A space that already exists without a colour (the first "Home") takes the
/// imported space's colour; one that has a colour keeps it.
@MainActor
@Test func mergedSpacesWithoutAColourTakeTheImportedOne() async throws {
    let store = try BrowserStore.inMemory()
    // The store starts with a "Home" space, as on first run.
    let home = try #require(try await store.spaces().first { $0.name == "Home" })
    let work = try await store.createSpace(name: "Work", icon: nil)
    try await store.setSetting(ImportWriter.spaceColorsKey, to: [work.id.rawValue: "#111111"])
    let plan = BrowserImport(kind: .arc, spaces: [
        ImportedSpace(id: "a", name: "home", colorHex: "#8B5CF6"),
        ImportedSpace(id: "b", name: "Work", colorHex: "#2563EB"),
    ])
    let summary = try await ImportWriter(store: store).write(plan, choices: ImportChoices.all(plan))
    #expect(summary.spacesMerged == 2)
    let colors = try await store.setting(ImportWriter.spaceColorsKey, as: [String: String].self)
    #expect(colors?[home.id.rawValue] == "#8B5CF6")
    #expect(colors?[work.id.rawValue] == "#111111")
}

@MainActor
@Test func choicesLeaveOutWhatIsUnchecked() async throws {
    let store = try BrowserStore.inMemory()
    let zen = try ZenSessionReader.read(Fixtures.zenSessions)
    let plan = BrowserImport(kind: .zen, spaces: zen.spaces, favorites: zen.favorites)
    let before = try await store.spaces().count
    let summary = try await ImportWriter(store: store).write(plan, choices: ImportChoices(
        spaces: ["main"], favorites: false, openTabs: false, bookmarks: .skip, history: false))
    #expect(summary.spacesCreated == 1)
    #expect(summary.tabs == 3)
    #expect(summary.folders == 3)
    #expect(try await store.favorites().isEmpty)
    #expect(try await store.spaces().count == before + 1)
    #expect(summary.description == "1 new space, 3 tabs, 3 folders")
}

/// Reads this Mac's real browsers and prints counts only (never URLs or titles).
/// Off by default: `KEYSTONE_IMPORT_REAL=1 swift test --filter readsRealProfiles`.
/// Each profile is also written into a throwaway in-memory store, twice, to check the sync.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["KEYSTONE_IMPORT_REAL"] == "1"))
func readsRealProfiles() async throws {
    let sources = BrowserSources()
    for source in sources.available() {
        let plan = sources.read(source)
        let spaces = plan.spaces.map { "\($0.pinnedTabCount) pinned/\($0.folderCount) folders/\($0.today.count) open" }
        print("[real] \(source.title): spaces \(spaces), favorites \(plan.favorites.count),",
              "bookmarks \(plan.bookmarkCount), history \(plan.history.count), warnings \(plan.warnings)")
        let writer = ImportWriter(store: try BrowserStore.inMemory())
        let start = Date()
        let first = try await writer.write(plan, choices: ImportChoices.all(plan))
        let again = try await writer.write(plan, choices: ImportChoices.all(plan))
        print("[real]   imported: \(first.description) in \(Int(Date().timeIntervalSince(start)))s; again: \(again.description)")
    }
}
