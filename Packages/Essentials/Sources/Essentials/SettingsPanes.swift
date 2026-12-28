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

/// One command and its shortcut, as Settings › Shortcuts searches them.
struct ShortcutRow: Identifiable, Equatable {
    var id: String
    var title: String
    var shortcut: String

    /// Commands that have a shortcut, by title; `query` matches the title or the shortcut, in any case.
    @MainActor
    static func rows(for commands: [Command], matching query: String = "") -> [ShortcutRow] {
        commands
            .compactMap { command in
                command.shortcut.map { ShortcutRow(id: command.id, title: command.title, shortcut: $0.description) }
            }
            .filter { matches(title: $0.title, shortcut: $0.shortcut, query: query) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// An empty query matches everything.
    static func matches(title: String, shortcut: String?, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || title.localizedCaseInsensitiveContains(query)
            || shortcut?.localizedCaseInsensitiveContains(query) == true
    }
}

/// Settings › Shortcuts: a search field, then every command with its shortcut to change, remove or reset.
struct ShortcutsSectionView: View {
    let editor: ShortcutsEditor
    @State private var query = ""

    private static let prompt = "Type a feature name or shortcut"

    var body: some View {
        let rows = editor.rows.filter {
            ShortcutRow.matches(title: $0.title, shortcut: $0.shortcut?.description, query: query)
        }
        TextField(Self.prompt, text: $query, prompt: Text(Self.prompt))
            .labelsHidden()
            .onAppear { editor.refresh() }
        if rows.isEmpty, !query.isEmpty {
            Text("No shortcut matches \u{201C}\(query)\u{201D}.").foregroundStyle(.secondary)
        }
        ForEach(rows) { ShortcutEditorRow(row: $0, editor: editor) }
        if !editor.conflicts.isEmpty {
            Label("\(editor.conflicts.count) shortcut conflict(s): \(editor.conflicts.joined(separator: ", "))",
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
        HStack {
            Spacer()
            Button("Restore Defaults") { editor.restoreDefaults() }
                .disabled(!editor.hasOverrides)
        }
    }
}

/// A command's row: a click on the shortcut records a new one.
private struct ShortcutEditorRow: View {
    let row: ShortcutsEditor.Row
    let editor: ShortcutsEditor

    private var isRecording: Bool { editor.recordingID == row.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(row.title) {
                HStack(spacing: 6) {
                    if row.isCustomized {
                        action("Reset to Default", icon: "arrow.uturn.backward") { editor.reset(id: row.id) }
                    }
                    if row.shortcut != nil, row.isEditable {
                        action("Remove Shortcut", icon: "xmark.circle") { editor.clear(id: row.id) }
                    }
                    recordButton
                }
            }
            // Here and not at the end of the list, which may be scrolled out of view.
            if isRecording, let message = editor.message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        // The row went away (search, another tab, closed window), so nothing shows that keys are captured.
        .onDisappear { if isRecording { editor.stopRecording() } }
    }

    private var recordButton: some View {
        Button {
            if isRecording { editor.stopRecording() } else { editor.startRecording(id: row.id) }
        } label: {
            label.frame(width: 110)
        }
        .disabled(!row.isEditable)
        .accessibilityLabel("Shortcut for \(row.title)")
        .accessibilityValue(isRecording ? "Type shortcut…" : row.shortcut?.description ?? "None")
    }

    @ViewBuilder private var label: some View {
        if isRecording {
            Text("Type shortcut…").foregroundStyle(Color.accentColor)
        } else if let shortcut = row.shortcut {
            Text(shortcut.description).font(.body.monospaced())
        } else {
            Text("None").foregroundStyle(.secondary)
        }
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: icon) }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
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
