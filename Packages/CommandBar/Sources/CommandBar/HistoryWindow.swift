import AppKit
import AppShell
import BrowserCore
import DesignSystem
import SwiftUI

/// History: entries grouped by day, search, delete one, clear a time range.
@MainActor
@Observable
final class HistoryModel {
    enum ClearRange: String, CaseIterable, Identifiable {
        case lastHour = "Last Hour"
        case today = "Today"
        case lastWeek = "Last 7 Days"
        case all = "All History"
        var id: String { rawValue }

        func since(_ now: Date, calendar: Calendar = .current) -> Date? {
            switch self {
            case .lastHour: now.addingTimeInterval(-3600)
            case .today: calendar.startOfDay(for: now)
            case .lastWeek: now.addingTimeInterval(-7 * 86400)
            case .all: nil
            }
        }
    }

    struct Day: Identifiable {
        var id: Date
        var entries: [HistoryEntry]
    }

    var query = "" {
        didSet { if query != oldValue { Task { await reload() } } }
    }
    private(set) var days: [Day] = []
    @ObservationIgnored let tabs: TabManager
    @ObservationIgnored var now: () -> Date = Date.init

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    private var profile: ProfileID? { tabs.activeSpace?.profileID }

    func reload() async {
        guard let profile else { return }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let entries: [HistoryEntry]
        if trimmed.isEmpty {
            entries = (try? await tabs.store.recentHistory(profile: profile, limit: 2000)) ?? []
        } else {
            entries = (try? await tabs.store.searchHistory(profile: profile, query: trimmed, limit: 500))?
                .map(\.entry)
                .sorted { $0.visitedAt > $1.visitedAt } ?? []
        }
        days = Self.group(entries)
    }

    static func group(_ entries: [HistoryEntry], calendar: Calendar = .current) -> [Day] {
        Dictionary(grouping: entries) { calendar.startOfDay(for: $0.visitedAt) }
            .map { Day(id: $0.key, entries: $0.value.sorted { $0.visitedAt > $1.visitedAt }) }
            .sorted { $0.id > $1.id }
    }

    func delete(_ entry: HistoryEntry) async {
        try? await tabs.store.deleteHistory(profile: entry.profileID, url: entry.url)
        await reload()
    }

    func clear(_ range: ClearRange) async {
        guard let profile else { return }
        let start = range.since(now())
        try? await tabs.store.clearHistory(profile: profile, since: start)
        FaviconCache.shared.removeSavedIcons(since: start)
        await reload()
    }

    func open(_ entry: HistoryEntry) async {
        guard let url = URL(string: entry.url) else { return }
        await tabs.openTab(url)
    }
}

struct HistoryView: View {
    @Bindable var model: HistoryModel
    @State private var confirming: HistoryModel.ClearRange?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search History", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                Menu("Clear…") {
                    ForEach(HistoryModel.ClearRange.allCases) { range in
                        Button(range.rawValue) { confirming = range }
                    }
                }
                .fixedSize()
            }
            .padding(12)
            List {
                ForEach(model.days) { day in
                    Section(day.id.formatted(date: .complete, time: .omitted)) {
                        ForEach(day.entries, id: \.url) { entry in row(entry) }
                    }
                }
            }
            .overlay {
                if model.days.isEmpty {
                    Text(model.query.isEmpty ? "No history yet" : "No matches").foregroundStyle(.secondary)
                }
            }
        }
        .frame(minWidth: 520, minHeight: 420)
        .task { await model.reload() }
        .confirmationDialog("Clear \(confirming?.rawValue.lowercased() ?? "")?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            Button("Clear", role: .destructive) {
                if let range = confirming { Task { await model.clear(range) } }
                confirming = nil
            }
        }
    }

    private func row(_ entry: HistoryEntry) -> some View {
        HStack {
            Text(entry.visitedAt.formatted(date: .omitted, time: .shortened))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title.isEmpty ? entry.url : entry.title).lineLimit(1)
                Text(Ranking.typedForm(of: entry.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { Task { await model.open(entry) } }
        .contextMenu {
            Button("Open in New Tab") { Task { await model.open(entry) } }
            Button("Copy URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.url, forType: .string)
            }
            Divider()
            Button("Delete from History") { Task { await model.delete(entry) } }
        }
    }
}

@MainActor
final class HistoryWindowController: NSWindowController {
    let model: HistoryModel

    init(tabs: TabManager) {
        model = HistoryModel(tabs: tabs)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "History"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: HistoryView(model: model))
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
