import AppShell
import BrowserCore
import Foundation
import Observation

/// The archive browser's state: entries grouped by day, then by space, filtered by a search.
@MainActor
@Observable
final class ArchiveModel {
    struct SpaceGroup: Identifiable, Equatable {
        /// Unique across days too: all groups share one lazy stack, which drops repeated ids.
        var id: String { "\(day.timeIntervalSinceReferenceDate)/\(spaceName)" }
        var day: Date
        var spaceName: String
        var entries: [ArchiveEntry]
    }

    struct Day: Identifiable, Equatable {
        var id: Date { date }
        var date: Date
        var spaces: [SpaceGroup]
    }

    static let purgeAge: TimeInterval = 30 * 86400

    var query = "" {
        didSet { if query != oldValue { regroup() } }
    }
    private(set) var days: [Day] = []
    private(set) var count = 0
    @ObservationIgnored private var entries: [ArchiveEntry] = []
    @ObservationIgnored let tabs: TabManager
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored var calendar = Calendar.current

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    func reload() async {
        entries = (try? await tabs.store.archiveEntries(limit: 5000)) ?? []
        regroup()
    }

    private func regroup() {
        let words = query.lowercased().split(separator: " ").map(String.init)
        let matching = entries.filter { entry in
            words.allSatisfy { entry.title.lowercased().contains($0) || entry.url.lowercased().contains($0) }
        }
        count = matching.count
        let names = Dictionary(uniqueKeysWithValues: tabs.spaces.map { ($0.id, $0.name) })
        let byDay = Dictionary(grouping: matching) { calendar.startOfDay(for: $0.archivedAt) }
        days = byDay.keys.sorted(by: >).map { day in
            let bySpace = Dictionary(grouping: byDay[day] ?? []) { names[$0.spaceID] ?? "Deleted Space" }
            let spaces = bySpace.keys.sorted().map { name in
                SpaceGroup(day: day, spaceName: name, entries: (bySpace[name] ?? []).sorted { $0.archivedAt > $1.archivedAt })
            }
            return Day(date: day, spaces: spaces)
        }
    }

    func title(for day: Date) -> String {
        if calendar.isDate(day, inSameDayAs: now()) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now()), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return day.formatted(date: .complete, time: .omitted)
    }

    /// Puts the tab back at the top of its space's Today and shows it.
    func restore(_ entry: ArchiveEntry) async {
        guard let item = try? await tabs.store.restore(entry.id) else { return }
        await tabs.activate(item.id)
        await reload()
    }

    func delete(_ entry: ArchiveEntry) async {
        try? await tabs.store.deleteArchiveEntry(entry.id)
        await reload()
    }

    /// "Clear entries older than 30 days". Returns how many went.
    @discardableResult
    func purgeOld() async -> Int {
        let removed = (try? await tabs.store.purgeArchive(olderThan: now().addingTimeInterval(-Self.purgeAge))) ?? 0
        await reload()
        return removed
    }

    static func reasonText(_ reason: ArchiveEntry.Reason) -> String {
        switch reason {
        case .auto: "Archived after being idle"
        case .closed: "Closed"
        case .manual: "Archived"
        }
    }
}
