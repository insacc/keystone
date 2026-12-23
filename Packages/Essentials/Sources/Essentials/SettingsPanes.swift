import AppKit
import AppShell
import SwiftUI

struct DownloadsSettingsView: View {
    let model: DownloadsModel
    let save: (URL) -> Void
    @State private var folder: URL?

    var body: some View {
        Form {
            Section {
                LabeledContent("Save downloads to") {
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: (folder ?? model.folder).path))
                            .resizable()
                            .frame(width: 16, height: 16)
                        Text((folder ?? model.folder).lastPathComponent)
                        Button("Change…") { choose() }
                    }
                }
            } footer: {
                Text("Downloaded files are marked as coming from the internet, so macOS checks them when first opened.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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

struct ShortcutsSettingsView: View {
    let registry: FeatureRegistry

    private struct Row: Identifiable {
        var id: String
        var title: String
        var shortcut: String
    }

    private var rows: [Row] {
        registry.commands.commands
            .compactMap { command in
                command.shortcut.map { Row(id: command.id, title: command.title, shortcut: $0.description) }
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(rows) {
                TableColumn("Command", value: \.title)
                TableColumn("Shortcut") { row in Text(row.shortcut).font(.body.monospaced()) }
                    .width(110)
            }
            let conflicts = registry.shortcuts.conflicts
            if !conflicts.isEmpty {
                Label("\(conflicts.count) shortcut conflict(s): \(conflicts.keys.map(\.description).joined(separator: ", "))",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
        .padding(20)
    }
}

struct SitePermissionsView: View {
    let controller: PermissionsController

    var body: some View {
        Form {
            Section {
                if controller.remembered.isEmpty {
                    Text("No site has asked for a permission yet.").foregroundStyle(.secondary)
                }
                ForEach(controller.remembered) { entry in
                    HStack {
                        Image(systemName: PermissionsController.icon(for: entry.kind))
                            .frame(width: 18)
                        VStack(alignment: .leading) {
                            Text(URL(string: entry.origin)?.host() ?? entry.origin)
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
        .formStyle(.grouped)
        .task { await controller.load() }
    }
}
