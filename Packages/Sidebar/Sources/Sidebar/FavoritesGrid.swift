import AppKit
import AppShell
import BrowserCore
import DesignSystem
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Favorites from BrowserCore, kept current.
@MainActor
@Observable
final class FavoritesModel {
    private(set) var favorites: [Favorite] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ store: BrowserStore) {
        task?.cancel()
        task = Task { [weak self] in
            do {
                for try await favorites in store.observeFavorites() { self?.favorites = favorites }
            } catch {}
        }
    }

    func stop() { task?.cancel() }
}

/// Arc-style cards of a fixed height, up to 4 per row; a short row stretches to the sidebar's width.
/// Tabs and links dropped here become favorites.
struct FavoritesGrid: View {
    let model: FavoritesModel
    let tabs: TabManager
    let actions: SidebarActions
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
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                    .foregroundStyle(.tertiary)
                    .overlay(Text("Drop tabs here for Favorites").font(.caption).foregroundStyle(.secondary))
                    .frame(height: isTargeted ? 52 : 0)
                    .opacity(isTargeted ? 1 : 0)
            } else {
                LazyVGrid(columns: columns, spacing: Self.spacing) {
                    ForEach(model.favorites, id: \.id) { favorite in
                        FavoriteTile(favorite: favorite, state: tileState(favorite))
                            .onTapGesture { Task { await actions.openFavorite(favorite) } }
                            .contextMenu {
                                Button("Remove from Favorites") {
                                    Task { try? await tabs.store.removeFavorite(favorite.id) }
                                }
                            }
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
        .accessibilityIdentifier("favorites")
    }

    private func tileState(_ favorite: Favorite) -> FavoriteTile.State {
        if FavoriteMatching.matches(favorite, url: tabs.activeTab?.state.url) { return .active }
        let loaded = tabs.tabStates.values.contains { !$0.isUnloaded && FavoriteMatching.matches(favorite, url: $0.url) }
        return loaded ? .loaded : .idle
    }

    private func accept(_ providers: [NSItemProvider], before: FavoriteID?) -> Bool {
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
            .chromeTile(isActive: state == .active)
            .help(favorite.title)
            .accessibilityLabel(favorite.title)
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var icon: some View {
        if let image = FaviconCache.shared.image(for: favorite.faviconURL, page: favorite.url) {
            Image(nsImage: image).resizable().frame(width: 20, height: 20)
        } else {
            Text(String(favorite.title.prefix(1)).uppercased())
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }
}
