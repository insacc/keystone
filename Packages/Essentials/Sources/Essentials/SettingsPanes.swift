import AppKit
import AppShell
import SwiftUI

/// Settings › Profiles › Downloads.
struct DownloadsSettingsView: View {
    let model: DownloadsModel
    let save: (URL) -> Void
    @State private var folder: URL?

    static let footer = "Downloaded files are marked as coming from the internet, so macOS checks them when first opened."

    var body: some View {
        LabeledContent("Save downloads to") {
            HStack {
                Image(nsImage: NSWorkspace.shared.icon(forFile: (folder ?? model.folder).path))
                    .resizable()
                    .frame(width: 16, height: 16)
                Text((folder ?? model.folder).lastPathComponent).lineLimit(1)
                Button("Change…") { choose() }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = model.folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        model.folder = url
        save(url)
    }
}

/// One command and its shortcut in Settings › Shortcuts.
struct ShortcutRow: Identifiable, Equatable {
    var id: String
    var title: String
    var shortcut: String

    /// Commands that have a shortcut, by title; `query` matches the title or the shortcut, in any case.
    @MainActor
    static func rows(for commands: [Command], matching query: String = "") -> [ShortcutRow] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return commands
            .compactMap { command in
                command.shortcut.map { ShortcutRow(id: command.id, title: command.title, shortcut: $0.description) }
            }
            .filter { row in
                query.isEmpty || row.title.localizedCaseInsensitiveContains(query)
                    || row.shortcut.localizedCaseInsensitiveContains(query)
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}

/// Settings › Shortcuts: every command with a shortcut, and a search field.
struct ShortcutsSettingsView: View {
    let registry: FeatureRegistry
    @State private var query = ""

    private static let prompt = "Type a feature name or shortcut"

    var body: some View {
        let rows = ShortcutRow.rows(for: registry.commands.commands, matching: query)
        let conflicts = registry.shortcuts.conflicts
        TextField(Self.prompt, text: $query, prompt: Text(Self.prompt))
            .labelsHidden()
        if rows.isEmpty {
            Text("No shortcut matches \u{201C}\(query)\u{201D}.").foregroundStyle(.secondary)
        }
        ForEach(rows) { row in
            LabeledContent(row.title) { Text(row.shortcut).font(.body.monospaced()) }
        }
        if !conflicts.isEmpty {
            Label("\(conflicts.count) shortcut conflict(s): \(conflicts.keys.map(\.description).joined(separator: ", "))",
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
    }
}

/// Settings › Profiles › Privacy and Security: remembered site permissions.
struct SitePermissionsView: View {
    let controller: PermissionsController

    var body: some View {
        if controller.remembered.isEmpty {
            // Before the saved decisions are loaded the list is empty, so this row loads them.
            Text("No site has asked for a permission yet.")
                .foregroundStyle(.secondary)
                .task { await controller.load() }
        }
        ForEach(controller.remembered) { entry in
            HStack {
                Image(systemName: PermissionsController.icon(for: entry.kind))
                    .frame(width: 18)
                VStack(alignment: .leading) {
                    Text(URL(string: entry.origin)?.host() ?? entry.origin).lineLimit(1)
                    Text(PermissionsController.title(for: entry.kind)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(entry.decision == .allow ? "Allowed" : "Blocked")
                    .foregroundStyle(entry.decision == .allow ? .green : .red)
                Button("Forget") { Task { await controller.forget(entry) } }
            }
        }
    }
}
