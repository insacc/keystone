import AppKit
import AppShell
import BrowserCore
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

/// Square icon tiles, 4 per row at the default width. Tabs and links dropped here become favorites.
struct FavoritesGrid: View {
    let model: FavoritesModel
    let tabs: TabManager
    let actions: SidebarActions
    @State private var isTargeted = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)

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
                LazyVGrid(columns: columns, spacing: 6) {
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
    @SwiftUI.State private var hovered = false

    var body: some View {
        // Arc shows the bare icon; a soft tile appears only when active or hovered.
        RoundedRectangle(cornerRadius: 9)
            .fill(Color.primary.opacity(state == .active ? 0.14 : (hovered ? 0.09 : 0)))
            .aspectRatio(1, contentMode: .fit)
            .overlay(icon)
            .overlay(alignment: .bottom) {
                if state != .idle {
                    Circle().fill(Color.primary.opacity(0.6)).frame(width: 4, height: 4).padding(.bottom, 4)
                }
            }
            .onHover { hovered = $0 }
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
