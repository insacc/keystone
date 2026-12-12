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
    nonisolated static func due(_ candidates: [Candidate], now: Date, protected: Set<SidebarItemID>) -> [SidebarItemID] {
        candidates.compactMap { candidate in
            guard candidate.section == .today, candidate.kind == .tab, !protected.contains(candidate.id),
                  let limit = candidate.limit, now.timeIntervalSince(candidate.lastUsed) > limit else { return nil }
            return candidate.id
        }
    }
}

/// Archives idle Today tabs at launch and every ten minutes (every 30 seconds
/// with the hidden debug interval set).
@MainActor
final class AutoArchiver {
    /// Hidden: archive after this many minutes instead of the spaces' settings.
    static let debugMinutesKey = "archive.debugMinutes"

    let tabs: TabManager
    var now: () -> Date = Date.init
    private(set) var debugMinutes: Int?
    private var task: Task<Void, Never>?

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    func load() async {
        debugMinutes = try? await tabs.store.setting(Self.debugMinutesKey, as: Int.self)
    }

    func setDebugMinutes(_ minutes: Int?) async {
        debugMinutes = minutes
        if let minutes {
            try? await tabs.store.setSetting(Self.debugMinutesKey, to: minutes)
        } else {
            try? await tabs.store.removeSetting(Self.debugMinutesKey)
        }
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
    /// Tabs that must stay: the active one, audible ones.
    var protected: Set<SidebarItemID> {
        var ids = Set(tabs.tabStates.filter { $0.value.isAudible }.keys)
        if let active = tabs.activeItemID { ids.insert(active) }
        return ids
    }

    /// Archives every due tab now. Returns their ids.
    @discardableResult
    func runOnce() async -> [SidebarItemID] {
        await tabs.store.flush()
        var candidates: [ArchivePolicy.Candidate] = []
        let spaces = (try? await tabs.store.spaces()) ?? tabs.spaces
        for space in spaces {
            let limit = debugMinutes.map { TimeInterval($0) * 60 } ?? space.archiveAfterHours.map { TimeInterval($0) * 3600 }
            let items = (try? await tabs.store.items(in: space.id)) ?? []
            candidates += items.map {
                .init(id: $0.id, section: $0.section, kind: $0.kind, lastUsed: $0.lastActiveAt ?? $0.createdAt, limit: limit)
            }
        }
        let due = ArchivePolicy.due(candidates, now: now(), protected: protected)
        for id in due { await tabs.archive(id, reason: .auto) }
        return due
    }

    func setInterval(_ interval: ArchiveInterval, for space: SpaceID) async {
        try? await tabs.store.updateSpace(space) { $0.archiveAfterHours = interval.hours }
    }
}
