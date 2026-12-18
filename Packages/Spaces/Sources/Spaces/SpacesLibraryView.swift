import BrowserCore
import DesignSystem
import SwiftUI

enum SpacesLibraryText {
    static let title = "Spaces"
    static let create = "New Space"
}

/// The Library's Spaces: switch, create, edit and delete.
struct SpacesLibraryView: View {
    let controller: SpacesController
    let open: (Space) -> Void
    let edit: (Space) -> Void
    let delete: (Space) -> Void
    let create: () -> Void
    /// Bumped when the theme palette changes, so themed accents redraw.
    @State private var paletteVersion = 0

    var body: some View {
        LibraryPane(title: SpacesLibraryText.title) {
            ChromeIconButton("plus", label: SpacesLibraryText.create, action: create)
        } content: {
            ForEach(controller.spaces, id: \.id) { row($0) }
        }
        .onReceive(NotificationCenter.default.publisher(for: Palette.didChange)) { _ in paletteVersion += 1 }
    }

    private func row(_ space: Space) -> some View {
        _ = paletteVersion
        let tint = controller.tint(of: space)
        let profileName = controller.profiles.first { $0.id == space.profileID }?.name ?? ""
        return LibraryRow(title: space.name, subtitle: profileName, isActive: space.id == controller.tabs.activeSpaceID,
                          action: { open(space) }, icon: {
            SpaceIcon(icon: space.icon, color: tint, size: 15).foregroundStyle(tint)
        })
        .contextMenu { SpaceMenu(space: space, controller: controller, edit: edit, delete: delete) }
    }
}
