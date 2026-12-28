import AppKit
import AppShell
import BrowserCore
import EngineKit
@testable import Sidebar
import Testing

/// A browser window with the real sidebar, kept far off screen.
@MainActor
struct GlanceHarness {
    static let calendarURL = "https://calendar.google.com/calendar/u/0/r"
    let shell: Shell
    let container: SidebarContainerView
    let controller: MainWindowController
    let window: NSWindow
    var tabs: TabManager { shell.tabManager }
    var glance: FavoriteGlanceModel { container.glance }
    var preview: FavoritePreviewController { container.preview }
    var actions: SidebarActions { SidebarActions(tabs: tabs) }
    var grid: FavoritesGrid {
        FavoritesGrid(model: container.favorites, tabs: tabs, actions: actions, glance: glance, preview: preview)
    }

    init(store: BrowserStore? = nil) async throws {
        shell = Shell(store: try store ?? BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-glance"))
        await shell.tabManager.start()
        let container = SidebarContainerView(shell: shell)
        self.container = container
        shell.registry.sidebarContent.setContent { _, _ in container }
        controller = MainWindowController(shell: shell)
        window = try #require(controller.window)
        window.setFrame(NSRect(x: -20_000, y: -20_000, width: 1000, height: 700), display: false)
        window.layoutIfNeeded()
        container.glance.emptyReadRetries = []
    }

    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Adds a favorite and waits until its tile is laid out.
    func addFavorite(_ url: String, title: String = "Favorite") async throws -> Favorite {
        let favorite = try await tabs.store.addFavorite(url: url, title: title)
        await waitFor {
            container.layoutSubtreeIfNeeded()
            return preview.tileFrames[favorite.id] != nil
        }
        return favorite
    }

    /// Opens the favorite's page, then another tab, so that the page is loaded but not on screen.
    func load(_ favorite: Favorite, pageTitle: String? = nil, events: String? = nil) async throws -> FakeTab {
        await tabs.openFavorite(favorite)
        let session = try #require(tabs.favoriteSessionID(for: favorite.id))
        let tab = try #require(tabs.liveTab(for: session) as? FakeTab)
        if let events { tab.javaScriptHandler = { $0 == CalendarMeetings.readScript ? events : nil } }
        if let pageTitle { tab.finishLoading(title: pageTitle) }
        _ = await tabs.openTab(try #require(URL(string: "https://other.test/")))
        let title = tab.state.title
        await waitFor { tabs.tabStates[session]?.title == title && tabs.tabStates[session]?.isLoading == false }
        return tab
    }

    /// A space with a profile of its own, not shown yet.
    func addSpaceWithProfile(_ name: String) async throws -> SpaceID {
        let profile = try await tabs.store.createProfile(name: name)
        let space = try await tabs.store.createSpace(name: name, profileID: profile.id)
        await waitFor { tabs.spaces.contains { $0.id == space.id } }
        return space.id
    }

    /// `readScript`'s result for one event that starts in `minutes` and lasts half an hour.
    static func events(startingIn minutes: Double, title: String = "Standup", links: [String] = []) throws -> String {
        let start = Date.now.addingTimeInterval(minutes * 60)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        func text(_ date: Date, _ format: String) -> String {
            formatter.dateFormat = format
            return formatter.string(from: date)
        }
        let label = "\(text(start, "h:mma")) to \(text(start.addingTimeInterval(1800), "h:mma")), \(title), "
            + text(start, "MMMM d, yyyy")
        let data = try JSONSerialization.data(withJSONObject: [["id": "e1", "label": label, "links": links]])
        return try #require(String(data: data, encoding: .utf8))
    }

    func finish() {
        preview.hide()
        glance.stop()
        container.favorites.stop()
        tabs.stop()
    }
}
