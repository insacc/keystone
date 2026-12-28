import AppKit
import AppShell
import BrowserCore
import DesignSystem
import EngineKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Favorites from BrowserCore, kept current.
@MainActor
@Observable
final class FavoritesModel {
    private(set) var favorites: [Favorite] = []
    /// The sidebar row being dragged, so a drop on the grid moves that tab instead of copying its URL.
    @ObservationIgnored private(set) var draggedItemID: SidebarItemID?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var dragObservers: [any NSObjectProtocol] = []

    /// The window closed: its sidebar stops following the store.
    deinit { task?.cancel() }

    func start(_ store: BrowserStore) {
        task?.cancel()
        task = Task { [weak self] in
            do {
                for try await favorites in store.observeFavorites() { self?.favorites = favorites }
            } catch {}
        }
        watchDrags()
    }

    func stop() {
        task?.cancel()
        removeDragObservers()
    }

    private func watchDrags() {
        removeDragObservers()
        let center = NotificationCenter.default
        dragObservers.append(center.addObserver(forName: SidebarDrag.began, object: nil, queue: .main) { [weak self] note in
            let id = note.object as? String
            MainActor.assumeIsolated { self?.draggedItemID = id.map(SidebarItemID.init) }
        })
        dragObservers.append(center.addObserver(forName: SidebarDrag.ended, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.draggedItemID = nil }
        })
    }

    private func removeDragObservers() {
        for observer in dragObservers { NotificationCenter.default.removeObserver(observer) }
        dragObservers.removeAll()
    }
}

/// Arc-style cards of a fixed height, up to 4 per row; a short row stretches to the sidebar's width.
/// Tabs and links dropped here become favorites.
struct FavoritesGrid: View {
    let model: FavoritesModel
    let tabs: TabManager
    let actions: SidebarActions
    var menuRegistry = SidebarItemMenuRegistry()
    /// The window it sits in; nil follows the focused one.
    var session: WindowSession?
    private var windowSession: WindowSession { session ?? tabs.currentSession }
    @State private var isTargeted = false

    /// Arc's Favorites: short cards of a fixed height that share the row's width.
    /// Measured against Arc (Dec 2026): cards ~47pt tall with 8pt gaps.
    static let tileHeight: CGFloat = 47
    static let spacing: CGFloat = 8
    static let maxColumns = 4

    private var columns: [GridItem] {
        let count = max(1, min(model.favorites.count, Self.maxColumns))
        return Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: count)
    }

    var body: some View {
        Group {
            if model.favorites.isEmpty {
                RoundedRectangle.continuous(CornerRadius.row)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                    .foregroundStyle(.tertiary)
                    .overlay(Text("Drop tabs here for Favorites").font(.caption).foregroundStyle(.secondary))
                    .frame(height: isTargeted ? 52 : 0)
                    .opacity(isTargeted ? 1 : 0)
            } else {
                LazyVGrid(columns: columns, spacing: Self.spacing) {
                    ForEach(model.favorites, id: \.id) { favorite in
                        FavoriteTile(favorite: favorite, state: tileState(favorite),
                                     liveIcon: liveTabState(favorite)?.favicon,
                                     audio: tileAudio(favorite),
                                     onSpeaker: { toggleMute(favorite) })
                            .onTapGesture { Task { await actions.openFavorite(favorite) } }
                            .contextMenu { menu(for: favorite) }
                            .onDrop(of: [.url], isTargeted: nil) { providers in
                                accept(providers, before: favorite.id)
                            }
                    }
                }
            }
        }
        .animation(.spring(duration: 0.15), value: model.favorites.map(\.id))
        .animation(.spring(duration: 0.15), value: isTargeted)
        .onDrop(of: [.url], isTargeted: $isTargeted) { providers in accept(providers, before: nil) }
        .onChange(of: liveFaviconURLs, initial: true) { _, icons in
            Task { await actions.rememberFavicons(icons, of: model.favorites) }
        }
        .accessibilityIdentifier("favorites")
    }

    /// The favorite's own page in this window's space.
    private func pageID(of favorite: Favorite) -> SidebarItemID? {
        tabs.favoriteSessionID(for: favorite.id, in: windowSession.activeSpaceID)
    }

    /// Idle without a live page, even when selected: a page can close itself (`window.close()`).
    func tileState(_ favorite: Favorite) -> FavoriteTile.State {
        guard let pageID = pageID(of: favorite), let page = tabs.tabStates[pageID] else { return .idle }
        if windowSession.activeItemID == pageID { return .active }
        return page.isUnloaded ? .idle : .loaded
    }

    /// The sound state of the favorite's own page; silent when it has none.
    func tileAudio(_ favorite: Favorite) -> TabAudio {
        guard let pageID = pageID(of: favorite) else { return .silent }
        return TabAudio(tabs.tabStates[pageID])
    }

    /// Mutes or unmutes the page the tile's badge reflects, without switching tabs.
    private func toggleMute(_ favorite: Favorite) {
        guard let pageID = pageID(of: favorite) else { return }
        actions.toggleMute(pageID)
    }

    private func menu(for favorite: Favorite) -> FavoriteMenu {
        let loadedTab = actions.loadedTab(for: favorite)
        // Split View moves stored sidebar items; a favorite's own page is not one.
        let sidebarTab = loadedTab.flatMap { tabs.isFavoriteSession($0.id) ? nil : $0 }
        return FavoriteMenu(favorite: favorite, loadedTab: loadedTab,
                            isMuted: loadedTab.flatMap { tabs.tabStates[$0.id]?.isMuted } ?? false,
                            canReplaceURL: actions.canReplaceURL(of: favorite),
                            canResetURL: actions.canResetURL(of: favorite),
                            contributedItems: sidebarTab.map { menuRegistry.items(for: $0) } ?? [],
                            actions: actions)
    }

    /// The favicon of a tab showing this favorite's site: the active tab first, else any tab.
    private func liveTabState(_ favorite: Favorite) -> TabState? {
        if let active = windowSession.activeTab?.state, FavoriteMatching.matches(favorite, url: active.url),
           active.faviconData != nil { return active }
        return tabs.tabStates.values.first { $0.faviconData != nil && FavoriteMatching.matches(favorite, url: $0.url) }
    }

    /// Web favicon URLs that open tabs report for each favorite, to save onto the favorite.
    private var liveFaviconURLs: [FavoriteID: String] {
        var icons: [FavoriteID: String] = [:]
        for favorite in model.favorites {
            guard let icon = liveTabState(favorite)?.faviconURL,
                  FavoriteMatching.isWebPage(icon) else { continue }
            icons[favorite.id] = icon.absoluteString
        }
        return icons
    }

    /// A sidebar tab dropped here moves into Favorites; any other link becomes a new favorite.
    private func accept(_ providers: [NSItemProvider], before: FavoriteID?) -> Bool {
        // AppKit delivers the drop before the drag session ends, so the dragged row is still known.
        if let dragged = model.draggedItemID, let item = tabs.item(dragged), item.kind == .tab {
            Task { @MainActor in await actions.moveToFavorites(item, before: before) }
            return true
        }
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in await actions.addFavorite(url: url, before: before) }
        }
        return true
    }
}

struct FavoriteTile: View {
    enum State { case idle, loaded, active }

    let favorite: Favorite
    let state: State
    /// The favicon of an open tab on this site, when it has one.
    let liveIcon: NSImage?
    /// Whether its page plays sound or is muted; a badge shows unless silent.
    let audio: TabAudio
    let onSpeaker: () -> Void

    var body: some View {
        // Arc's Favorites sit on visible cards: always there, lighter on hover, brightest when active.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: FavoritesGrid.tileHeight)
            .overlay(icon)
            .overlay(alignment: .bottom) {
                if state != .idle {
                    Circle().fill(Color.primary.opacity(0.6)).frame(width: 4, height: 4).padding(.bottom, 4)
                }
            }
            .overlay(alignment: .topTrailing) {
                if audio != .silent {
                    Button(action: onSpeaker) {
                        Image(systemName: audio.symbol)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                    .help(audio.actionLabel)
                    .accessibilityLabel(audio.actionLabel)
                }
            }
            .chromeTile(isActive: state == .active)
            .help(favorite.title)
            .accessibilityLabel(favorite.title)
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var icon: some View {
        if let image = liveIcon ?? FaviconCache.shared.image(for: favorite.faviconURL, page: favorite.url) {
            Image(nsImage: image).resizable().frame(width: 20, height: 20)
        } else if let monogram = Self.monogram(title: favorite.title, url: favorite.url) {
            Text(monogram)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
        } else {
            Image(systemName: "globe")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }

    /// The first letter or digit of the title, past an unread-count badge such as `(8) ` and never
    /// punctuation, else the first letter of the site's host, uppercased; nil when there is neither.
    nonisolated static func monogram(title: String, url: String) -> String? {
        let alphanumerics = CharacterSet.letters.union(.decimalDigits)
        func isAlphanumeric(_ character: Character) -> Bool {
            character.unicodeScalars.allSatisfy { alphanumerics.contains($0) }
        }
        let unbadged = title.replacingOccurrences(of: #"^\s*[(\[]\d+\+?[)\]]\s*"#, with: "",
                                                  options: .regularExpression)
        if let character = unbadged.first(where: isAlphanumeric) ?? title.first(where: isAlphanumeric) {
            return String(character).uppercased()
        }
        let hostLetter = FavoriteMatching.host(url)?.first { character in
            character.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) }
        }
        return hostLetter.map { String($0).uppercased() }
    }
}
