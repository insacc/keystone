import AppShell
import BrowserCore
import EngineKit
import Foundation

/// "Archive Today tabs after" choices, as stored in `Space.archiveAfterHours`.
enum ArchiveInterval: Int, CaseIterable, Identifiable {
    case twelveHours = 12
    case day = 24
    case week = 168
    case month = 720
    case never = 0

    var id: Int { rawValue }

    /// The value for `Space.archiveAfterHours` (nil never archives).
    var hours: Int? { self == .never ? nil : rawValue }

    var title: String {
        switch self {
        case .twelveHours: "12 hours"
        case .day: "24 hours"
        case .week: "7 days"
        case .month: "30 days"
        case .never: "Never"
        }
    }

    /// The closest choice for a stored value (other values come from imports).
    static func closest(to hours: Int?) -> ArchiveInterval {
        guard let hours else { return .never }
        return allCases.filter { $0 != .never }.min { abs($0.rawValue - hours) < abs($1.rawValue - hours) } ?? .day
    }
}

/// Which Today tabs are due for the archive.
enum ArchivePolicy {
    struct Candidate: Equatable {
        var id: SidebarItemID
        var section: SidebarItem.Section
        var kind: SidebarItem.Kind
        var lastUsed: Date
        /// Idle limit of its space in seconds; nil never archives.
        var limit: TimeInterval?
    }

    /// Today tabs idle longer than their space's limit, except the `protected` ones
    /// (the active tab, tabs playing audio or using the camera or microphone).
    /// Top-level tabs and splits of one space. A split's last use is its most
    /// recently used pane; panes themselves are never archived alone.
    nonisolated static func candidates(_ items: [SidebarItem], limit: TimeInterval?) -> [Candidate] {
        let splits = Set(items.filter { $0.kind == .split }.map(\.id))
        let used = { (item: SidebarItem) in item.lastActiveAt ?? item.createdAt }
        return items.compactMap { item in
            if let parent = item.parentID, splits.contains(parent) { return nil }
            var lastUsed = used(item)
            if item.kind == .split {
                lastUsed = items.filter { $0.parentID == item.id }.map(used).max() ?? lastUsed
            }
            return Candidate(id: item.id, section: item.section, kind: item.kind, lastUsed: lastUsed, limit: limit)
        }
    }

    nonisolated static func due(_ candidates: [Candidate], now: Date, protected: Set<SidebarItemID>) -> [SidebarItemID] {
        candidates.compactMap { candidate in
            guard candidate.section == .today, candidate.kind == .tab || candidate.kind == .split,
                  !protected.contains(candidate.id),
                  let limit = candidate.limit, now.timeIntervalSince(candidate.lastUsed) > limit else { return nil }
            return candidate.id
        }
    }
}

/// Archives idle Today tabs at launch and every ten minutes (every 30 seconds
/// with a debug interval set).
@MainActor
final class AutoArchiver {
    /// Older builds saved the debug interval here, where it silently beat the spaces' settings.
    static let debugMinutesKey = "archive.debugMinutes"
    /// Archive after this many minutes instead of the spaces' settings, for this run only.
    static let debugMinutesVariable = "KEYSTONE_ARCHIVE_DEBUG_MINUTES"

    let tabs: TabManager
    var now: () -> Date = Date.init
    private(set) var debugMinutes: Int?
    private var task: Task<Void, Never>?

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    func load() async {
        debugMinutes = ProcessInfo.processInfo.environment[Self.debugMinutesVariable]
            .flatMap { Int($0) }
            .flatMap { $0 > 0 ? $0 : nil }
        try? await tabs.store.removeSetting(Self.debugMinutesKey)
    }

    func setDebugMinutes(_ minutes: Int?) {
        debugMinutes = minutes
    }

    /// Takes over the schedule from TabManager's housekeeping.
    func start() {
        tabs.archivesStaleTabsAutomatically = false
        task?.cancel()
        task = Task { [weak self] in
            await self?.load()
            await self?.runOnce()
            while !Task.isCancelled {
                let seconds = self?.debugMinutes == nil ? 600 : 30
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, !Task.isCancelled else { return }
                await self.runOnce()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    // REQUEST: docs/requests/08-archive.md (camera / microphone in use). Until
    // EngineKit reports capture, tabs using them are only protected while audible.
    /// Tabs that must stay: the active one in each window, audible ones.
    var protected: Set<SidebarItemID> {
        var ids = Set(tabs.tabStates.filter { $0.value.isAudible }.keys)
        ids.formUnion(tabs.sessions.compactMap(\.activeItemID))
        return ids
    }

    /// Archives every due tab now. Returns their ids.
    @discardableResult
    func runOnce() async -> [SidebarItemID] {
        await tabs.store.flush()
        var candidates: [ArchivePolicy.Candidate] = []
        var protected = protected
        // The launch sweep can run before TabManager has restored the selection.
        if tabs.activeItemID == nil {
            guard let state = try? await tabs.store.windowState() else { return [] }
            if let space = state.activeSpaceID, let remembered = state.activeItemBySpace[space] {
                protected.insert(remembered)
            }
        }
        let spaces = (try? await tabs.store.spaces()) ?? tabs.spaces
        for space in spaces {
            let limit = debugMinutes.map { TimeInterval($0) * 60 } ?? space.archiveAfterHours.map { TimeInterval($0) * 3600 }
            let items = (try? await tabs.store.items(in: space.id)) ?? []
            candidates += ArchivePolicy.candidates(items, limit: limit)
            // A split goes as a whole, and stays while any of its panes is protected.
            for pane in items where protected.contains(pane.id) {
                if let parent = pane.parentID { protected.insert(parent) }
            }
        }
        let due = ArchivePolicy.due(candidates, now: now(), protected: protected)
        for id in due { await tabs.archive(id, reason: .auto) }
        return due
    }

    func setInterval(_ interval: ArchiveInterval, for space: SpaceID) async {
        try? await tabs.store.updateSpace(space) { $0.archiveAfterHours = interval.hours }
    }

    func setIntervalForAllSpaces(_ interval: ArchiveInterval) async {
        let spaces = (try? await tabs.store.spaces()) ?? tabs.spaces
        for space in spaces { await setInterval(interval, for: space.id) }
    }
}
