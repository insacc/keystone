import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit
@testable import Sidebar
import SwiftUI
import Testing

@MainActor
private func makeShell(isIncognito: Bool) async throws -> (Shell, SidebarContainerView) {
    let shell = Shell(store: try .inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-sidebar-incognito"), isIncognito: isIncognito)
    shell.registry.install(SidebarFeature())
    await shell.tabManager.start()
    return (shell, SidebarContainerView(shell: shell))
}

@MainActor
private func favoritesGrid(_ container: SidebarContainerView) -> NSView? {
    container.subviews.compactMap { $0 as? NSStackView }.first?
        .arrangedSubviews.first { $0 is NSHostingView<FavoritesGrid> }
}

@MainActor
private func menuTitles(_ container: SidebarContainerView, for entry: SidebarEntry?) -> [String] {
    let menu = NSMenu()
    container.outline.menuBuilder.fill(menu, for: entry)
    return menu.items.map(\.title)
}

/// An incognito sidebar offers nothing that leads to a space, a live folder or Favorites. The
/// commands of other features are checked in App/Sources/FeatureCheck.swift.
@MainActor
@Test(arguments: [true, false]) func incognitoSidebarsLeaveOutSpacesLiveFoldersAndFavorites(isIncognito: Bool) async throws {
    let (shell, container) = try await makeShell(isIncognito: isIncognito)
    defer { shell.tabManager.stop() }
    let commands = shell.registry.commands
    #expect((commands.command(SidebarFeature.newLiveFolderCommandID) == nil) == isIncognito)
    #expect(commands.command("sidebar.newFolder") != nil)
    #expect(favoritesGrid(container)?.isHidden == isIncognito)
    let bottomBar = SidebarBottomBar(registry: shell.registry, tabs: shell.tabManager,
                                     actions: SidebarActions(tabs: shell.tabManager), onNewTab: {})
    #expect(bottomBar.showsNormalOnlyItems == !isIncognito)

    let id = try #require(await shell.tabManager.openTab(URL(string: "https://a.test/")!))
    for _ in 0..<100 where container.outline.rows.entry(for: id) == nil {
        try await Task.sleep(for: .milliseconds(10))
    }
    let entry: SidebarEntry? = container.outline.rows.entry(for: id)
    #expect(entry != nil)
    let tabItems = menuTitles(container, for: entry)
    #expect(tabItems.contains("Duplicate"))
    #expect(tabItems.contains("Add to Favorites") == !isIncognito)
    let generalItems = menuTitles(container, for: nil)
    #expect(generalItems.contains("New Folder"))
    #expect(generalItems.contains(LiveFolderText.newLiveFolder) == !isIncognito)
}

/// Icons come from the session's own cache.
@MainActor
@Test func incognitoBackMenuUsesTheSessionsIcons() async throws {
    let (shell, _) = try await makeShell(isIncognito: true)
    defer { shell.tabManager.stop() }
    let favicons = shell.tabManager.favicons
    #expect(favicons !== FaviconCache.shared)
    let image = NSImage(size: NSSize(width: 7, height: 7), flipped: false) { _ in true }
    let page = URL(string: "https://icons-\(UUID().uuidString.lowercased()).test/")!
    favicons.store(image, for: try #require(FaviconCache.fallbackURL(forPage: page.absoluteString)))
    let tab = FakeEngine().makeIncognitoProfile(id: "p").makeTab(url: page, options: TabOptions())
    let entry = NavigationEntry(id: 0, url: page, title: "Page")
    let menu = BackButton.Coordinator.menu(for: [entry], in: tab, favicons: favicons)
    #expect(menu.items.first?.image?.representations.first?.size == image.representations.first?.size)
}
