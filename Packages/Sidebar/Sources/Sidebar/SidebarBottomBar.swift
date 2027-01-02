import AppShell
import DesignSystem
import SwiftUI

/// Library button, the space switcher slot (modules add bottom-bar sections), and the "+" menu.
struct SidebarBottomBar: View {
    let registry: FeatureRegistry
    let tabs: TabManager
    let actions: SidebarActions
    let onNewTab: () -> Void
    /// The window it sits in; nil follows the focused one.
    var session: WindowSession?

    /// The Library, "New Live Folder" and "New Space". An incognito window has no space switcher,
    /// so there would be no way back from a new space.
    var showsNormalOnlyItems: Bool { !tabs.isIncognito }

    var body: some View {
        HStack(spacing: 4) {
            if showsNormalOnlyItems {
                ChromeIconButton("books.vertical", label: "Library") {
                    registry.commands.perform("library.show")
                }
                .disabled(registry.commands.command("library.show") == nil)
            }

            Spacer(minLength: 0)
            ForEach(registry.sidebarSections.sections(in: .bottomBar)) { $0.makeView() }
                .environment(\.windowSession, session)
            Spacer(minLength: 0)

            Menu {
                Button("New Tab", action: onNewTab)
                Button("New Folder") {
                    guard let space = tabs.activeSpaceID else { return }
                    Task { await actions.newFolder(in: space) }
                }
                if showsNormalOnlyItems {
                    Button(LiveFolderText.newLiveFolder) { _ = registry.commands.perform(SidebarFeature.newLiveFolderCommandID) }
                }
                if registry.commands.command("note.new") != nil {
                    Button("New Note") { _ = registry.commands.perform("note.new") }
                }
                if showsNormalOnlyItems {
                    Button("New Space") { newSpace() }
                }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: ChromeIconButton.defaultSize.width, height: ChromeIconButton.defaultSize.height)
            .chromeHover()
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
