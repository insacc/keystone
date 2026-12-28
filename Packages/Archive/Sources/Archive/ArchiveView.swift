import AppKit
import AppShell
import BrowserCore
import DesignSystem
import SwiftUI

enum ArchiveLibraryText {
    static let title = "Archived Tabs"
    static let searchPrompt = "Search archived tabs"
    static let more = "Archive Options"
    static let clearOld = "Clear Entries Older Than 30 Days"
    static let emptyTitle = "No Archived Tabs"
    static let noMatchesTitle = "No Matches"
    static let emptyDetail = "Closed tabs and idle Today tabs land here."
    static let restore = "Restore to Today"
    static let copyLink = "Copy Link"
    static let delete = "Delete from Archive"

    static func caption(time: String, url: String) -> String { "\(time) · \(url)" }
    static func tooltip(reason: String) -> String { "\(reason). Click to restore to Today." }
}

/// The Library's Archived Tabs: search, by day and space, restore, delete, purge.
struct ArchiveView: View {
    @Bindable var model: ArchiveModel

    var body: some View {
        LibraryPane(title: ArchiveLibraryText.title, searchPrompt: ArchiveLibraryText.searchPrompt, query: $model.query) {
            LibraryMenu(label: ArchiveLibraryText.more) {
                Button(ArchiveLibraryText.clearOld) { Task { await model.purgeOld() } }
            }
        } content: {
            if model.days.isEmpty {
                LibraryEmptyState(icon: "archivebox",
                                  title: model.query.isEmpty ? ArchiveLibraryText.emptyTitle : ArchiveLibraryText.noMatchesTitle,
                                  detail: ArchiveLibraryText.emptyDetail)
            } else {
                list
            }
        }
        .task { await model.reload() }
    }

    /// Rows sit directly in the pane's lazy stack, so only those on screen load their icons.
    private var list: some View {
        ForEach(model.days) { day in
            LibraryGroupHeader(model.title(for: day.date))
            ForEach(day.spaces) { group in
                LibraryGroupHeader(group.spaceName)
                ForEach(group.entries, id: \.id) { entry in
                    ArchiveRow(entry: entry, model: model)
                }
            }
        }
    }
}

private struct ArchiveRow: View {
    let entry: ArchiveEntry
    let model: ArchiveModel

    var body: some View {
        LibraryRow(title: entry.title.isEmpty ? entry.url : entry.title,
                   subtitle: ArchiveLibraryText.caption(time: entry.archivedAt.formatted(date: .omitted, time: .shortened),
                                                        url: entry.url),
                   action: restore) {
            icon
        } accessory: {
            ChromeIconButton("trash", label: ArchiveLibraryText.delete, pointSize: 12, action: delete)
        }
        .help(ArchiveLibraryText.tooltip(reason: ArchiveModel.reasonText(entry.reason)))
        .contextMenu {
            Button(ArchiveLibraryText.restore, action: restore)
            Button(ArchiveLibraryText.copyLink) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.url, forType: .string)
            }
            Button(ArchiveLibraryText.delete, action: delete)
        }
    }

    @ViewBuilder private var icon: some View {
        if let favicon = FaviconCache.shared.image(for: entry.faviconURL, page: entry.url) {
            Image(nsImage: favicon).resizable().frame(width: 16, height: 16)
        } else {
            Image(systemName: entry.reason == .auto ? "moon.zzz" : "xmark.square").foregroundStyle(.secondary)
        }
    }

    private func restore() { Task { await model.restore(entry) } }
    private func delete() { Task { await model.delete(entry) } }
}

enum ArchiveSettingsText {
    static let allSpaces = "All Spaces"
    static let mixed = "Mixed"
    static let caption = "Archive Today tabs after"
    static let footer = "Idle Today tabs move to the archive. Pinned tabs, favorites, the open tab and tabs playing sound stay."
}

/// Settings › Profiles › Auto-Archive: "Archive Today tabs after", for all spaces at once or per space.
struct ArchiveSettingsView: View {
    let tabs: TabManager
    let archiver: AutoArchiver

    /// The limit every space shares; nil when they differ.
    private var sharedInterval: ArchiveInterval? {
        let intervals = Set(tabs.spaces.map { ArchiveInterval.closest(to: $0.archiveAfterHours) })
        return intervals.count == 1 ? intervals.first : nil
    }

    var body: some View {
        let showsAllSpaces = tabs.spaces.count > 1
        if showsAllSpaces {
            Picker(selection: Binding(
                get: { sharedInterval },
                set: { interval in
                    guard let interval else { return }
                    Task { await archiver.setIntervalForAllSpaces(interval) }
                })) {
                if sharedInterval == nil {
                    Text(ArchiveSettingsText.mixed).tag(ArchiveInterval?.none)
                }
                ForEach(ArchiveInterval.allCases) { Text($0.title).tag(Optional($0)) }
            } label: {
                label(ArchiveSettingsText.allSpaces, showsCaption: true)
            }
        }
        ForEach(tabs.spaces, id: \.id) { space in
            Picker(selection: Binding(
                get: { ArchiveInterval.closest(to: space.archiveAfterHours) },
                set: { interval in Task { await archiver.setInterval(interval, for: space.id) } })) {
                ForEach(ArchiveInterval.allCases) { Text($0.title).tag($0) }
            } label: {
                label(space.name, showsCaption: !showsAllSpaces)
            }
        }
    }

    /// The card's first row says what the times mean.
    private func label(_ name: String, showsCaption: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).lineLimit(1)
            if showsCaption {
                Text(ArchiveSettingsText.caption).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
