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
