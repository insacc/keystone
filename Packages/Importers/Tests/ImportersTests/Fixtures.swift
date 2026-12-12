import Foundation
@testable import Importers
import SQLite3

/// Small made-up profiles in the shapes the real browsers write
/// (docs/arc-import.md, docs/zen-import.md). No real browsing data.
enum Fixtures {
    static func json(_ value: Any) -> Data {
        // swiftlint:disable:next force_try
        try! JSONSerialization.data(withJSONObject: value)
    }

    // MARK: Arc

    /// Two spaces. Work: pinned "Docs" folder holding a tab and a nested "Specs" folder,
    /// a split view, an easel (skipped), and two open tabs. Personal: one pinned tab.
    /// Favorites: two tabs in the top-apps container.
    static var arcSidebar: Data {
        func tab(_ id: String, _ parent: String, _ url: String, _ title: String, renamed: String? = nil) -> [String: Any] {
            let data: [String: Any] = ["tab": ["savedURL": url, "savedTitle": title]]
            var item: [String: Any] = ["id": id, "parentID": parent, "childrenIds": [String](), "data": data]
            if let renamed { item["title"] = renamed }
            return item
        }
        func container(_ id: String, _ children: [String], data: [String: Any] = ["itemContainer": [String: Any]()],
                       title: String? = nil, parent: String? = nil) -> [String: Any] {
            var item: [String: Any] = ["id": id, "childrenIds": children, "data": data]
            if let title { item["title"] = title }
            if let parent { item["parentID"] = parent }
            return item
        }
        let items: [[String: Any]] = [
            container("fav", ["f1", "f2"]),
            tab("f1", "fav", "https://mail.example/", "Mail"),
            tab("f2", "fav", "https://cal.example/", "Calendar"),
            container("work-pinned", ["docs", "split", "easel", "w3"]),
            container("docs", ["w1", "specs"], data: ["list": [String: Any]()], title: "Docs", parent: "work-pinned"),
            tab("w1", "docs", "https://docs.example/a", "Doc A", renamed: "Roadmap"),
            container("specs", ["w2"], data: ["list": [String: Any]()], title: "Specs", parent: "docs"),
            tab("w2", "specs", "https://docs.example/spec", "Spec"),
            container("split", ["s1", "s2"], data: ["splitView": ["layout": "horizontal"]], parent: "work-pinned"),
            tab("s1", "split", "https://left.example/", "Left"),
            tab("s2", "split", "https://right.example/", "Right"),
            container("easel", [], data: ["easel": [String: Any]()], parent: "work-pinned"),
            tab("w3", "work-pinned", "https://tracker.example/", "Tracker"),
            container("work-today", ["t1", "t2", "t3"]),
            tab("t1", "work-today", "https://news.example/", "News"),
            tab("t2", "work-today", "https://search.example/?q=1", "Search"),
            tab("t3", "work-today", "arc://settings", "Settings"),
            container("home-pinned", ["h1"]),
            tab("h1", "home-pinned", "https://bank.example/", "Bank"),
            container("home-today", []),
        ]
        let color: [String: Any] = ["red": 0.2, "green": 0.4, "blue": 1.0, "alpha": 1]
        let theme: [String: Any] = ["background": ["single": ["_0": ["style": ["color": ["_0": color]]]]]]
        let work: [String: Any] = [
            "id": "work", "title": "Work",
            "containerIDs": ["unpinned", "work-today", "pinned", "work-pinned"],
            "customInfo": ["iconType": ["emoji_v2": "💼"], "windowTheme": theme],
        ]
        let home: [String: Any] = [
            "id": "home", "title": "Personal",
            "containerIDs": ["pinned", "home-pinned", "unpinned", "home-today"],
        ]
        let spaces: [Any] = ["work", work, "home", home]
        var flatItems: [Any] = []
        for item in items { flatItems += [item["id"] as Any, item] }
        let main: [String: Any] = ["spaces": spaces, "items": flatItems, "topAppsContainerIDs": [["default": true], "fav"]]
        let global: [String: Any] = ["global": [String: Any]()]
        return json(["sidebar": ["containers": [global, main]]])
    }

    // MARK: Zen

    /// One workspace "Main": two essentials, pinned tabs in a "Dev" folder with a nested
    /// "Repos" folder, an ungrouped pinned tab, an empty "Later" folder, a glance (skipped)
    /// and an open tab. A second workspace "Side" with one open tab.
    static var zenSessions: Data {
        func tab(_ url: String, _ title: String, space: String = "main", pinned: Bool = false, essential: Bool = false,
                 group: String? = nil, glance: Bool = false, initial: String? = nil) -> [String: Any] {
            var tab: [String: Any] = [
                "entries": [["url": "https://old.example/", "title": "Old"], ["url": url, "title": title]],
                "index": 2, "pinned": pinned, "zenEssential": essential, "zenWorkspace": space, "zenIsGlance": glance,
                "image": "https://\(URL(string: url)?.host ?? "x")/favicon.ico", "lastAccessed": 1_700_000_000_000,
            ]
            if let group { tab["groupId"] = group }
            if let initial { tab["_zenPinnedInitialState"] = ["entry": ["url": initial, "title": "Pinned \(title)"]] }
            return tab
        }
        let tabs: [[String: Any]] = [
            tab("https://mail.example/", "Mail", pinned: true, essential: true),
            tab("https://chat.example/", "Chat", pinned: true, essential: true),
            tab("https://ci.example/", "CI", pinned: true, group: "dev"),
            tab("https://git.example/repo", "Repo", pinned: true, group: "repos", initial: "https://git.example/"),
            tab("https://wiki.example/", "Wiki", pinned: true),
            tab("https://peek.example/", "Peek", glance: true),
            tab("https://read.example/", "Article"),
            tab("https://side.example/", "Side tab", space: "side"),
        ]
        let folders: [[String: Any]] = [
            ["id": "dev", "name": "Dev", "pinned": true, "workspaceId": "main"],
            ["id": "repos", "name": "Repos", "pinned": true, "workspaceId": "main", "parentId": "dev"],
            ["id": "later", "name": "Later", "pinned": true, "workspaceId": "main", "emptyTabIds": ["x"]],
        ]
        let mainTheme: [String: Any] = ["type": "gradient", "gradientColors": [["c": [255, 128, 0], "isCustom": false]]]
        let spaces: [[String: Any]] = [
            ["uuid": "main", "name": "Main", "icon": "🏠", "theme": mainTheme],
            ["uuid": "side", "name": "Side", "theme": ["type": "gradient", "gradientColors": [Any]()]],
        ]
        return json(["tabs": tabs, "folders": folders, "groups": folders, "spaces": spaces, "splitViewData": [Any]()])
    }

    // MARK: Chromium

    static var chromeBookmarks: Data {
        let reading: [[String: Any]] = [
            ["type": "url", "name": "Essay", "url": "https://essay.example/"],
            ["type": "url", "name": "Internal", "url": "chrome://settings"],
        ]
        let bar: [[String: Any]] = [
            ["type": "url", "name": "Example", "url": "https://example.com/"],
            ["type": "folder", "name": "Reading", "children": reading],
        ]
        let roots: [String: Any] = [
            "bookmark_bar": ["children": bar],
            "other": ["children": [["type": "url", "name": "Other", "url": "https://other.example/"]]],
            "synced": ["children": [Any]()],
        ]
        return json(["roots": roots])
    }

    /// A History database like Chrome's `urls` table.
    static func makeChromeHistory(at url: URL) throws {
        try sqlite(at: url, """
            CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, typed_count INTEGER,
                              last_visit_time INTEGER, hidden INTEGER);
            INSERT INTO urls VALUES (1, 'https://example.com/', 'Example', 7, 0, 13350000000000000, 0);
            INSERT INTO urls VALUES (2, 'https://hidden.example/', 'Hidden', 1, 0, 13350000000000000, 1);
            INSERT INTO urls VALUES (3, 'chrome://history', 'History', 1, 0, 13350000000000000, 0);
            INSERT INTO urls VALUES (4, 'https://older.example/', 'Older', 2, 0, 13340000000000000, 0);
            """)
    }

    // MARK: Firefox

    /// A places.sqlite with the standard roots, a toolbar folder and history.
    static func makePlaces(at url: URL) throws {
        try sqlite(at: url, """
            CREATE TABLE moz_places(id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, hidden INTEGER,
                                    last_visit_date INTEGER);
            CREATE TABLE moz_bookmarks(id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER, parent INTEGER, position INTEGER,
                                       title TEXT, guid TEXT);
            INSERT INTO moz_places VALUES (1, 'https://zen.example/', 'Zen', 4, 0, 1700000000000000);
            INSERT INTO moz_places VALUES (2, 'https://docs.example/', 'Docs', 1, 0, 1690000000000000);
            INSERT INTO moz_places VALUES (3, 'place:sort=8', NULL, 0, 0, NULL);
            INSERT INTO moz_bookmarks VALUES (1, 2, NULL, 0, 0, '', 'root________');
            INSERT INTO moz_bookmarks VALUES (2, 2, NULL, 1, 0, 'menu', 'menu________');
            INSERT INTO moz_bookmarks VALUES (3, 2, NULL, 1, 1, 'toolbar', 'toolbar_____');
            INSERT INTO moz_bookmarks VALUES (4, 2, NULL, 1, 2, 'unfiled', 'unfiled_____');
            INSERT INTO moz_bookmarks VALUES (5, 1, 1, 3, 1, 'Zen home', 'a');
            INSERT INTO moz_bookmarks VALUES (6, 2, NULL, 3, 0, 'Work', 'b');
            INSERT INTO moz_bookmarks VALUES (7, 1, 2, 6, 0, NULL, 'c');
            INSERT INTO moz_bookmarks VALUES (8, 1, 3, 2, 0, 'Recent', 'd');
            """)
    }

    private static func sqlite(at url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }

    static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ks-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
