import AppKit
import AppShell
import BrowserCore
import SwiftUI

/// The archive browser (Library): search, by day and space, restore, delete, purge.
struct ArchiveView: View {
    @Bindable var model: ArchiveModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search archived tabs", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                Button("Clear Entries Older Than 30 Days") { Task { await model.purgeOld() } }
            }
            .padding(10)
            Divider()
            if model.days.isEmpty {
                ContentUnavailableView(model.query.isEmpty ? "No Archived Tabs" : "No Matches",
                                       systemImage: "archivebox",
                                       description: Text("Closed tabs and idle Today tabs land here."))
                    .frame(maxHeight: .infinity)
            } else {
                list
            }
        }
        .frame(minWidth: 520, minHeight: 420)
    }

    private var list: some View {
        List {
            ForEach(model.days) { day in
                Section(model.title(for: day.date)) {
                    ForEach(day.spaces) { group in
                        Text(group.spaceName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(group.entries, id: \.id) { entry in
                            ArchiveRow(entry: entry, model: model)
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
    }
}

private struct ArchiveRow: View {
    let entry: ArchiveEntry
    let model: ArchiveModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.reason == .auto ? "moon.zzz" : "xmark.square")
                .foregroundStyle(.secondary)
                .help(ArchiveModel.reasonText(entry.reason))
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title.isEmpty ? entry.url : entry.title).lineLimit(1)
                Text(entry.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(entry.archivedAt.formatted(date: .omitted, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
            Button {
                Task { await model.delete(entry) }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete from Archive")
            .accessibilityLabel("Delete \(entry.title)")
        }
        .contentShape(Rectangle())
        .onTapGesture { Task { await model.restore(entry) } }
        .help("Restore to Today")
        .contextMenu {
            Button("Restore to Today") { Task { await model.restore(entry) } }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.url, forType: .string)
            }
            Button("Delete from Archive") { Task { await model.delete(entry) } }
        }
    }
}

@MainActor
final class ArchiveWindowController: NSWindowController {
    let model: ArchiveModel

    init(tabs: TabManager) {
        model = ArchiveModel(tabs: tabs)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: true)
        window.title = "Archive"
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("KeystoneArchive")
        window.contentViewController = NSHostingController(rootView: ArchiveView(model: model))
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func present() {
        showWindow(nil)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        Task { await model.reload() }
    }
}

enum ArchiveSettingsText {
    static let allSpaces = "All Spaces"
    static let mixed = "Mixed"
}

/// Settings › Archive: "Archive Today tabs after", for all spaces at once or per space.
struct ArchiveSettingsView: View {
    let tabs: TabManager
    let archiver: AutoArchiver

    /// The limit every space shares; nil when they differ.
    private var sharedInterval: ArchiveInterval? {
        let intervals = Set(tabs.spaces.map { ArchiveInterval.closest(to: $0.archiveAfterHours) })
        return intervals.count == 1 ? intervals.first : nil
    }

    var body: some View {
        Form {
            Section {
                if tabs.spaces.count > 1 {
                    Picker(ArchiveSettingsText.allSpaces, selection: Binding(
                        get: { sharedInterval },
                        set: { interval in
                            guard let interval else { return }
                            Task { await archiver.setIntervalForAllSpaces(interval) }
                        })) {
                        if sharedInterval == nil {
                            Text(ArchiveSettingsText.mixed).tag(ArchiveInterval?.none)
                        }
                        ForEach(ArchiveInterval.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                }
                ForEach(tabs.spaces, id: \.id) { space in
                    Picker(space.name, selection: Binding(
                        get: { ArchiveInterval.closest(to: space.archiveAfterHours) },
                        set: { interval in Task { await archiver.setInterval(interval, for: space.id) } })) {
                        ForEach(ArchiveInterval.allCases) { Text($0.title).tag($0) }
                    }
                }
            } header: {
                Text("Archive Today tabs after")
            } footer: {
                Text("Idle Today tabs move to the archive. Pinned tabs, favorites, the open tab and tabs playing sound stay.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
