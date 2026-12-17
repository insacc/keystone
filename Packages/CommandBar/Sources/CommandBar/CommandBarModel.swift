import AppKit
import AppShell
import BrowserCore
import DesignSystem
import Observation

/// State and behaviour of the command bar; the view only renders it.
@MainActor
@Observable
final class CommandBarModel {
    enum Mode: Equatable {
        /// ⌘T: results open in a new tab.
        case newTab
        /// ⌘L: results load in the current tab; the field starts with its URL.
        case currentTab
    }

    private(set) var mode: Mode = .newTab
    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    private(set) var results: [CommandBarResult] = []
    var selection = 0
    private(set) var suggestions: [String] = []
    /// Bumped to (re)focus the field and select its text.
    private(set) var focusRequest = 0

    @ObservationIgnored let tabs: TabManager
    @ObservationIgnored let commands: CommandRegistry
    @ObservationIgnored let providers: CommandBarProviderRegistry?
    @ObservationIgnored var pool = CandidatePool()
    @ObservationIgnored let fetcher: SuggestionFetcher
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored var now: () -> Date = Date.init

    init(tabs: TabManager, commands: CommandRegistry, providers: CommandBarProviderRegistry? = nil,
         fetcher: SuggestionFetcher? = nil) {
        self.tabs = tabs
        self.commands = commands
        self.providers = providers
        self.fetcher = fetcher ?? SuggestionFetcher(searchTemplate: tabs.searchTemplate)
    }

    var selectedResult: CommandBarResult? { results.indices.contains(selection) ? results[selection] : nil }

    // MARK: Opening

    func prepare(_ mode: Mode) async {
        self.mode = mode
        fetcher.searchTemplate = tabs.searchTemplate
        pool = await Self.loadPool(tabs: tabs, commands: commands)
        for provider in providers?.providers ?? [] {
            pool.provided.append(.init(id: provider.id, title: provider.title, limit: provider.limit,
                                       items: await provider.load()))
        }
        suggestions = []
        let initial = mode == .currentTab ? (tabs.activeTab?.state.url?.absoluteString ?? "") : ""
        if query == initial { queryChanged() } else { query = initial }
        focusRequest += 1
    }

    static func loadPool(tabs: TabManager, commands: CommandRegistry) async -> CandidatePool {
        var pool = CandidatePool()
        for space in tabs.spaces {
            let items = (try? await tabs.store.items(in: space.id)) ?? []
            for item in items where item.kind == .tab {
                let state = tabs.tabStates[item.id]
                let live = tabs.liveTab(for: item.id) != nil && state?.isUnloaded == false
                let title = item.titleOverride ?? state.map { $0.title.isEmpty ? item.displayTitle : $0.title }
                    ?? item.displayTitle
                guard let url = state?.url?.absoluteString ?? item.currentURL ?? item.pinnedURL else { continue }
                let favicon = state?.faviconURL?.absoluteString ?? item.faviconURL
                // A live tab's icon is already in memory: share it, so its row needs no fetch.
                if let image = state?.favicon, let favicon { FaviconCache.shared.store(image, for: favicon) }
                pool.tabs.append(.init(id: item.id, title: title, url: url, spaceName: space.name,
                                       isPinned: item.section == .pinned, isOpen: live, lastActive: item.lastActiveAt,
                                       inCurrentSpace: space.id == tabs.activeSpaceID, faviconURL: favicon))
            }
        }
        pool.favorites = (try? await tabs.store.favorites()) ?? []
        if let profile = tabs.activeSpace?.profileID {
            pool.history = (try? await tabs.store.recentHistory(profile: profile, limit: 3000)) ?? []
        }
        pool.commands = commands.commands
            .filter { !$0.id.hasPrefix("commandbar.") && $0.isEnabled() }
            .map { .init(id: $0.id, title: $0.title, keywords: $0.keywords, shortcut: $0.shortcut?.description) }
        return pool
    }

    // MARK: Typing

    private func queryChanged() {
        rebuild()
        let current = query
        fetcher.request(current) { [weak self] suggestions in
            guard let self, self.query == current else { return }
            self.suggestions = suggestions
            self.rebuild(keepingSelection: true)
        }
    }

    func rebuild(keepingSelection: Bool = false) {
        let previous = selectedResult?.id
        results = ResultBuilder.results(for: query, pool: pool, suggestions: suggestions,
                                        searchTemplate: tabs.searchTemplate, now: now())
        if keepingSelection, let previous, let index = results.firstIndex(where: { $0.id == previous }) {
            selection = index
        } else {
            selection = 0
        }
    }

    func moveSelection(_ delta: Int) {
        guard !results.isEmpty else { return }
        selection = (selection + delta + results.count) % results.count
    }

    /// Tab: completes the field to the highlighted result's address.
    func autocomplete() {
        guard let completion = selectedResult?.completion else { return }
        query = ResultBuilder.completionText(for: completion)
    }

    // MARK: Acting

    /// Opens the highlighted result. `background` (⌘Enter) opens URLs in a background tab.
    func activateSelection(background: Bool = false) async {
        guard let result = selectedResult else { return }
        await activate(result, background: background)
    }

    func activate(_ result: CommandBarResult, background: Bool = false) async {
        close()
        switch result.kind {
        case .open(let url), .history(let url), .favorite(let url):
            await open(url, background: background)
        case .search(let text), .suggestion(let text):
            if let url = AddressInput.searchURL(text, template: tabs.searchTemplate) {
                await open(url, background: background)
            }
        case .switchToTab(let id), .pinned(let id):
            await tabs.activate(id)
        case .command(let id):
            commands.perform(id)
        case .provided(let key):
            pool.providedItem(key)?.action()
        }
    }

    private func open(_ url: URL, background: Bool) async {
        if mode == .currentTab, !background, let tab = tabs.activeTab {
            tab.load(url)
        } else {
            await tabs.openTab(url, activate: !background)
        }
    }

    func close() {
        fetcher.cancel()
        onClose?()
    }
}
