import SwiftUI

/// Settings › Extensions: add from the Chrome Web Store, turn on or off, remove.
struct ExtensionsSettingsView: View {
    let controller: ExtensionsController
    let browseWebStore: () -> Void
    @State private var input = ""

    private var canAdd: Bool {
        !controller.isInstalling && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            Section("Add an extension") {
                HStack {
                    TextField("Chrome Web Store link or ID", text: $input)
                        .onSubmit(add)
                    Button(controller.isInstalling ? "Adding…" : "Add", action: add)
                        .disabled(!canAdd)
                }
                if let error = controller.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Button("Browse Chrome Web Store", action: browseWebStore)
            }
            Section {
                if controller.extensions.isEmpty {
                    Text("No extensions yet.").foregroundStyle(.secondary)
                }
                ForEach(controller.extensions) { item in
                    row(item)
                }
                if controller.needsRestart {
                    Label("Quit and reopen Keystone to apply your changes.", systemImage: "arrow.clockwise")
                }
            } header: {
                Text("Installed")
            } footer: {
                Text("""
                Extensions run in every profile and can read the pages you visit. Toolbar buttons and \
                popups aren't supported yet. To update an extension, add it again.
                """)
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ item: InstalledExtension) -> some View {
        HStack {
            Toggle(isOn: Binding(get: { item.isEnabled }, set: { controller.setEnabled($0, for: item) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).lineLimit(1)
                    Text("Version \(item.version)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            Button("Remove") { controller.remove(item) }
                .accessibilityLabel("Remove \(item.name)")
        }
    }

    private func add() {
        guard canAdd else { return }
        Task {
            if await controller.add(input) { input = "" }
        }
    }
}
