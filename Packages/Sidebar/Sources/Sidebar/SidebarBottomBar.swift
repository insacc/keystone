import AppShell
import SwiftUI

/// Library button, the space switcher slot (modules add bottom-bar sections), and the "+" menu.
struct SidebarBottomBar: View {
    let registry: FeatureRegistry
    let tabs: TabManager
    let actions: SidebarActions
    let onNewTab: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button {
                registry.commands.perform("library.show")
            } label: {
                Image(systemName: "books.vertical").frame(width: 26, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Library")
            .accessibilityLabel("Library")
            .disabled(registry.commands.command("library.show") == nil)

            Spacer(minLength: 0)
            ForEach(registry.sidebarSections.sections(in: .bottomBar)) { $0.makeView() }
            Spacer(minLength: 0)

            Menu {
                Button("New Tab", action: onNewTab)
                Button("New Folder") {
                    guard let space = tabs.activeSpaceID else { return }
                    Task { await actions.newFolder(in: space) }
                }
                if registry.commands.command("note.new") != nil {
                    Button("New Note") { _ = registry.commands.perform("note.new") }
                }
                Button("New Space") { newSpace() }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New")
            .accessibilityLabel("New")
        }
        .foregroundStyle(.secondary)
        .frame(height: 30)
    }

    /// The Spaces feature (Phase 7) registers "space.new"; until then create one directly.
    private func newSpace() {
        if registry.commands.perform("space.new") { return }
        Task {
            guard let space = try? await tabs.store.createSpace(name: "Space \(tabs.spaces.count + 1)") else { return }
            await tabs.switchToSpace(space.id)
        }
    }
}
