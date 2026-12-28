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
    var glance = FavoriteGlanceModel()
    var preview: FavoritePreviewController?
    private var windowSession: WindowSession { session ?? tabs.currentSession }
    @State private var isTargeted = false

    /// Arc's Favorites: short cards of a fixed height that share the row's width.
    /// Measured against Arc (Dec 2026): cards ~47pt tall with 8pt gaps.
    static let tileHeight: CGFloat = 47
    static let spacing: CGFloat = 8
    static let maxColumns = 4
    /// The grid's own space. It fills its hosting view, so this is that view's space too.
    nonisolated static let coordinateSpace = "favorites"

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
                        tile(favorite)
                            .modifier(FavoritePreviewTrigger(favorite: favorite, preview: preview))
                            .onTapGesture { open(favorite) }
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
        .coordinateSpace(.named(Self.coordinateSpace))
        .accessibilityIdentifier("favorites")
    }

    /// The favorite's own page in this window's space.
    private func pageID(of favorite: Favorite) -> SidebarItemID? {
        tabs.favoriteSessionID(for: favorite.id, in: windowSession.activeSpaceID)
    }

    func tileState(_ favorite: Favorite) -> FavoriteTile.State {
        FavoriteTile.State(favorite, tabs: tabs, session: windowSession)
    }

    /// Only a calendar's tile counts down, so only that one redraws on a timer.
    @ViewBuilder private func tile(_ favorite: Favorite) -> some View {
        if CalendarMeetings.isGoogleCalendar(favorite) {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                tile(favorite, meetingCaption: meetingCaption(favorite, now: .now))
            }
        } else {
            tile(favorite, meetingCaption: nil)
        }
    }

    private func tile(_ favorite: Favorite, meetingCaption: String?) -> FavoriteTile {
        FavoriteTile(favorite: favorite, state: tileState(favorite),
                     liveIcon: actions.liveIconState(for: favorite, in: windowSession)?.favicon,
                     audio: tileAudio(favorite),
                     onSpeaker: { toggleMute(favorite) },
                     unread: glance.unread(for: favorite),
                     meetingCaption: meetingCaption)
    }

    func meetingCaption(_ favorite: Favorite, now: Date) -> String? {
        glance.nextMeeting(for: favorite, now: now).flatMap { CalendarMeetings.caption(for: $0, now: now) }
    }

    private func open(_ favorite: Favorite) {
        preview?.hide()
        Task { await actions.openFavorite(favorite) }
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

    func menu(for favorite: Favorite) -> FavoriteMenu {
        let loadedTab = actions.loadedTab(for: favorite)
        // Split View moves stored sidebar items; a favorite's own page is not one.
        let sidebarTab = loadedTab.flatMap { tabs.isFavoriteSession($0.id) ? nil : $0 }
        return FavoriteMenu(favorite: favorite, loadedTab: loadedTab,
                            isMuted: loadedTab.flatMap { tabs.tabStates[$0.id]?.isMuted } ?? false,
                            canReplaceURL: actions.canReplaceURL(of: favorite),
                            canResetURL: actions.canResetURL(of: favorite),
                            contributedItems: sidebarTab.map { menuRegistry.items(for: $0) } ?? [],
                            actions: actions, glance: glance)
    }

    /// Web favicon URLs that open tabs report for each favorite, to save onto the favorite.
    private var liveFaviconURLs: [FavoriteID: String] {
        var icons: [FavoriteID: String] = [:]
        for favorite in model.favorites {
            guard let icon = actions.liveIconState(for: favorite, in: windowSession)?.faviconURL,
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

extension SidebarActions {
    /// The state of a tab whose favicon stands for this favorite's site: the window's active tab
    /// first, else any tab. `session` is the window's (the focused one's by default).
    func liveIconState(for favorite: Favorite, in session: WindowSession? = nil) -> TabState? {
        if let active = (session ?? tabs.currentSession).activeTab?.state, FavoriteMatching.matches(favorite, url: active.url),
           active.faviconData != nil { return active }
        return tabs.tabStates.values.first { $0.faviconData != nil && FavoriteMatching.matches(favorite, url: $0.url) }
    }
}

struct FavoriteTile: View {
    enum State {
        case idle, loaded, active

        /// Idle without a live page, even when selected: a page can close itself (`window.close()`).
        /// `session` is the window's (the focused one's by default).
        @MainActor
        init(_ favorite: Favorite, tabs: TabManager, session: WindowSession? = nil) {
            let session = session ?? tabs.currentSession
            guard let pageID = tabs.favoriteSessionID(for: favorite.id, in: session.activeSpaceID),
                  let page = tabs.tabStates[pageID] else {
                self = .idle
                return
            }
            if session.activeItemID == pageID {
                self = .active
            } else {
                self = page.isUnloaded ? .idle : .loaded
            }
        }
    }

    let favorite: Favorite
    let state: State
    /// The favicon of an open tab on this site, when it has one.
    let liveIcon: NSImage?
    /// Whether its page plays sound or is muted; a badge shows unless silent.
    let audio: TabAudio
    let onSpeaker: () -> Void
    /// The unread count in its page's title.
    var unread: Int?
    /// Time to the next meeting; it takes the loaded dot's place.
    var meetingCaption: String?

    var accessibilityTitle: String {
        unread.map { FavoriteGlanceText.tileLabel(favorite.title, unread: $0) } ?? favorite.title
    }

    var body: some View {
        // Arc's Favorites sit on visible cards: always there, lighter on hover, brightest when active.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: FavoritesGrid.tileHeight)
            .overlay(FavoriteIcon(favorite: favorite, liveIcon: liveIcon, size: 20))
            .overlay(alignment: .bottom) {
                if let meetingCaption {
                    Text(meetingCaption)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 2)
                } else if state != .idle {
                    Circle().fill(Color.primary.opacity(0.6)).frame(width: 4, height: 4).padding(.bottom, 4)
                }
            }
            .overlay(alignment: .topLeading) {
                if let unread {
                    Text(FavoriteUnread.label(unread))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor))
                        .padding(4)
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
            // The other tiles show the preview card instead; an empty string means no tooltip.
            .help(state == .active ? favorite.title : "")
            .accessibilityLabel(accessibilityTitle)
            .accessibilityAddTraits(.isButton)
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

/// The favorite's favicon, else its monogram, else a globe.
struct FavoriteIcon: View {
    let favorite: Favorite
    /// The favicon of an open tab on this site, when it has one.
    let liveIcon: NSImage?
    let size: CGFloat

    var body: some View {
        if let image = liveIcon ?? FaviconCache.shared.image(for: favorite.faviconURL, page: favorite.url) {
            Image(nsImage: image).resizable().frame(width: size, height: size)
        } else if let monogram = FavoriteTile.monogram(title: favorite.title, url: favorite.url) {
            Text(monogram)
                .font(.system(size: size * 0.75, weight: .semibold))
                .foregroundStyle(.secondary)
        } else {
            Image(systemName: "globe")
                .font(.system(size: size * 0.75, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }
}
