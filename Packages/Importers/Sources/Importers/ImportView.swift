import AppKit
import SwiftUI

/// Import from Arc, Zen or Chrome: pick a browser, check what to bring, import.
struct ImportView: View {
    @Bindable var controller: ImportController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            sourcePicker
            Divider()
            content
            Spacer(minLength: 0)
            Text("Passwords aren't imported. Export them from your old browser into your password manager "
                 + "(or into Keystone's later), and keep the export file somewhere safe or delete it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(minWidth: 460, minHeight: 420)
        .onAppear { controller.refresh() }
    }

    private var sourcePicker: some View {
        HStack {
            Picker("Import from", selection: $controller.selected) {
                if controller.available.isEmpty { Text("No browsers found").tag(BrowserSource?.none) }
                ForEach(controller.available) { source in
                    Text(source.title).tag(Optional(source))
                }
            }
            .onChange(of: controller.selected) { controller.reset() }
            Button("Choose Folder…", action: chooseFolder)
                .help("A copy of another Mac's Arc, Zen or Chrome profile folder")
        }
    }

    @ViewBuilder private var content: some View {
        switch controller.phase {
        case .idle:
            Button("Read \(controller.selected?.kind.name ?? "Browser")") { Task { await controller.read() } }
                .keyboardShortcut(.defaultAction)
                .disabled(controller.selected == nil)
        case .reading:
            ProgressView("Reading…")
        case .preview:
            if let plan = controller.plan { ImportPreview(controller: controller, plan: plan) }
        case .importing:
            ProgressView("Importing…")
        case let .done(summary):
            Label("Imported \(summary.description).", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            // Say where the tabs went: a new space is easy to miss in the switcher.
            ForEach(summary.spaces, id: \.id) { space in
                Label(space.description, systemImage: "square.stack")
                    .font(.callout)
            }
            if summary.spaceToShow != nil {
                Text("Keystone switched to the imported space. Switch spaces in the sidebar's bottom bar or with ⌃1–9.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Import again any time: only what is new comes across.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Done") { controller.reset() }
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Button("Try Again") { controller.reset() }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose a folder with Arc's StorableSidebar.json, a Zen profile, or a Chrome profile."
        guard panel.runModal() == .OK, let url = panel.url, controller.useFolder(url) else { return }
        controller.reset()
    }
}

/// What will come across, with a checkbox for each part.
private struct ImportPreview: View {
    @Bindable var controller: ImportController
    let plan: BrowserImport

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if !plan.spaces.isEmpty {
                    Text("Spaces").font(.headline)
                    ForEach(plan.spaces) { space in
                        Toggle(isOn: spaceBinding(space.id)) {
                            VStack(alignment: .leading) {
                                Text([space.icon, space.name].compactMap { $0 }.joined(separator: " "))
                                Text(counts(space)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Text("Also").font(.headline)
                if !plan.favorites.isEmpty {
                    Toggle("Favorites (\(plan.favorites.count))", isOn: $controller.choices.favorites)
                }
                if plan.spaces.contains(where: { !$0.today.isEmpty }) {
                    Toggle("Open tabs, into Today", isOn: $controller.choices.openTabs)
                }
                if !plan.bookmarks.isEmpty {
                    Picker("Bookmarks (\(plan.bookmarkCount))", selection: $controller.choices.bookmarks) {
                        Text("Don't import").tag(ImportChoices.BookmarksTarget.skip)
                        ForEach(controller.bookmarkTargets, id: \.target) { option in
                            Text("Into \(option.name)'s Pinned").tag(option.target)
                        }
                    }
                }
                if !plan.history.isEmpty {
                    Toggle("History (\(plan.history.count) pages)", isOn: $controller.choices.history)
                }
                ForEach(plan.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                if plan.isEmpty { Text("Nothing to import was found.").foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack {
            Spacer()
            Button("Cancel") { controller.reset() }
            Button("Import") { Task { await controller.runImport() } }
                .keyboardShortcut(.defaultAction)
                .disabled(plan.isEmpty)
        }
    }

    private func counts(_ space: ImportedSpace) -> String {
        var parts = ["\(space.pinnedTabCount) pinned"]
        if space.folderCount > 0 { parts.append("\(space.folderCount) folder\(space.folderCount == 1 ? "" : "s")") }
        if !space.today.isEmpty { parts.append("\(space.today.count) open") }
        return parts.joined(separator: " · ")
    }

    private func spaceBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { controller.choices.spaces.contains(id) },
                set: { isOn in
                    if isOn { controller.choices.spaces.insert(id) } else { controller.choices.spaces.remove(id) }
                    // Bookmarks can't go into a space that isn't imported.
                    if case let .imported(target) = controller.choices.bookmarks, !controller.choices.spaces.contains(target) {
                        controller.choices.bookmarks = controller.bookmarkTargets.first?.target ?? .skip
                    }
                })
    }
}
