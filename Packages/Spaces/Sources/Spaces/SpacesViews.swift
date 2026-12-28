import AppKit
import AppShell
import BrowserCore
import DesignSystem
import SwiftUI

/// A space's icon: an SF Symbol, an emoji, or a dot in its colour.
struct SpaceIcon: View {
    let icon: String?
    let color: Color
    var size: CGFloat = 13

    var body: some View {
        if let icon, !icon.isEmpty {
            if NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil {
                Image(systemName: icon).font(.system(size: size, weight: .medium))
            } else {
                Text(icon).font(.system(size: size))
            }
        } else {
            Circle().fill(color).frame(width: size * 0.6, height: size * 0.6)
        }
    }
}

/// One icon per space in the sidebar's bottom bar. Like Arc, the active one is drawn
/// in its colour at full strength; the others are dimmed. No box around it.
struct SpaceSwitcher: View {
    let controller: SpacesController
    let edit: (Space) -> Void
    let delete: (Space) -> Void
    /// The window it sits in: its space is the highlighted one, and a click switches it.
    @Environment(\.windowSession) private var windowSession
    /// Bumped when the theme palette changes, so themed accents redraw.
    @State private var paletteVersion = 0

    private func tint(_ space: Space) -> Color {
        _ = paletteVersion
        return controller.tint(of: space)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(controller.spaces, id: \.id) { space in
                let active = space.id == (windowSession?.activeSpaceID ?? controller.tabs.activeSpaceID)
                let color = tint(space)
                Button {
                    if let windowSession { controller.tabs.makeCurrent(windowSession) }
                    Task { await controller.switchTo(space.id) }
                } label: {
                    SpaceIcon(icon: space.icon, color: active ? color : .secondary, size: active ? 14 : 13)
                        .foregroundStyle(active ? color : .secondary)
                        .opacity(active ? 1 : 0.55)
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.chrome)
                .help(space.name)
                .accessibilityLabel(space.name)
                .accessibilityAddTraits(active ? .isSelected : [])
                .contextMenu { SpaceMenu(space: space, controller: controller, edit: edit, delete: delete) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Palette.didChange)) { _ in paletteVersion += 1 }
    }
}

/// A space's context menu, in the switcher and the Library.
struct SpaceMenu: View {
    let space: Space
    let controller: SpacesController
    let edit: (Space) -> Void
    let delete: (Space) -> Void

    var body: some View {
        Button("Edit \u{201C}\(space.name)\u{201D}…") { edit(space) }
        Button("Delete \u{201C}\(space.name)\u{201D}…") { delete(space) }
            .disabled(controller.spaces.count < 2)
    }
}

/// Create / edit a space: name, icon, colour, profile.
struct SpaceSheet: View {
    @State var draft: SpaceDraft
    let title: String
    let profiles: [Profile]
    let save: (SpaceDraft) -> Void
    let cancel: () -> Void
    /// Theming's picker (gradient, intensity, appearance, grain) when installed.
    var themeEditor: SpaceThemeEditor?
    @State private var newProfileName = ""

    static let suggestedIcons = [
        "house", "briefcase", "book", "graduationcap", "hammer", "paintbrush",
        "gamecontroller", "music.note", "cart", "airplane", "heart", "star",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            TextField("Name", text: $draft.name).textFieldStyle(.roundedBorder)
            iconPicker
            colorPicker
            if let themeEditor { themeEditor($draft.theme, draft.colorHex) }
            profilePicker
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save") { save(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.isValid)
            }
        }
        .padding(20)
        .frame(width: themeEditor == nil ? 380 : 440)
    }

    private var iconPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Icon")
                TextField("Emoji or SF Symbol name", text: $draft.icon).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 4) {
                ForEach(Self.suggestedIcons, id: \.self) { symbol in
                    Button { draft.icon = symbol } label: {
                        Image(systemName: symbol).frame(width: 22, height: 22)
                    }
                    .buttonStyle(.chrome(active: draft.icon == symbol))
                    .accessibilityLabel(symbol)
                }
            }
        }
    }

    private var colorPicker: some View {
        HStack(spacing: 6) {
            Text("Colour")
            ForEach(SpaceColor.palette) { color in
                Button { draft.colorHex = color.hex } label: {
                    Circle().fill(color.color).frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Color.primary, lineWidth: draft.colorHex == color.hex ? 2 : 0))
                }
                .buttonStyle(.plain)
                .help(color.name)
                .accessibilityLabel(color.name)
            }
        }
    }

    static let newProfileTag = "\u{0}new"

    private var profilePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Profile", selection: Binding(
                get: {
                    if case .existing(let id) = draft.profile { return id.rawValue }
                    return Self.newProfileTag
                },
                set: { tag in
                    draft.profile = tag == Self.newProfileTag ? .new(newProfileName) : .existing(ProfileID(tag))
                })) {
                ForEach(profiles, id: \.id) { Text($0.name).tag($0.id.rawValue) }
                Divider()
                Text("New Profile…").tag(Self.newProfileTag)
            }
            if case .new = draft.profile {
                TextField("New profile name", text: $newProfileName)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: newProfileName) { _, name in draft.profile = .new(name) }
                Text("A new profile has its own cookies, logins and history storage.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Settings › Profiles: rename and delete.
struct ProfilesSettingsView: View {
    let controller: SpacesController
    let confirmDelete: (Profile) -> Bool

    var body: some View {
        Form {
            Section {
                ForEach(controller.profiles, id: \.id) { profile in
                    ProfileRow(profile: profile, controller: controller, confirmDelete: confirmDelete)
                }
            } footer: {
                Text("Each profile keeps its own cookies, logins, cache and site data. Spaces choose their profile.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ProfileRow: View {
    let profile: Profile
    let controller: SpacesController
    let confirmDelete: (Profile) -> Bool
    @State private var name = ""

    var body: some View {
        let users = controller.spaces(using: profile.id)
        HStack {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 180)
                .onSubmit { Task { try? await controller.renameProfile(profile.id, to: name) } }
            Text(users.isEmpty ? "No spaces" : users.map(\.name).joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button("Delete…") {
                guard confirmDelete(profile) else { return }
                Task { try? await controller.deleteProfile(profile.id) }
            }
            .disabled(!controller.canDelete(profile.id))
            .help(controller.canDelete(profile.id) ? "Delete this profile and its data"
                                                   : "Move its spaces to another profile first")
        }
        .onAppear { name = profile.name }
    }
}
