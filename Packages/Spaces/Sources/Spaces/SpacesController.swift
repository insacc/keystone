import AppKit
import AppShell
import BrowserCore
import DesignSystem
import SwiftUI

/// A space's accent colour.
public struct SpaceColor: Hashable, Sendable, Identifiable {
    public let name: String
    public let hex: String
    public var id: String { hex }

    public static let palette: [SpaceColor] = [
        SpaceColor(name: "Blue", hex: "#3B82F6"),
        SpaceColor(name: "Purple", hex: "#8B5CF6"),
        SpaceColor(name: "Pink", hex: "#EC4899"),
        SpaceColor(name: "Red", hex: "#EF4444"),
        SpaceColor(name: "Orange", hex: "#F97316"),
        SpaceColor(name: "Yellow", hex: "#EAB308"),
        SpaceColor(name: "Green", hex: "#22C55E"),
        SpaceColor(name: "Teal", hex: "#14B8A6"),
        SpaceColor(name: "Gray", hex: "#6B7280"),
    ]

    public var color: Color { Color(nsColor: Self.nsColor(hex) ?? .controlAccentColor) }

    nonisolated static func nsColor(_ hex: String) -> NSColor? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

/// What the space sheet edits.
struct SpaceDraft: Equatable {
    enum ProfileChoice: Hashable {
        case existing(ProfileID)
        case new(String)
    }

    var name = ""
    var icon = ""
    var colorHex = SpaceColor.palette[0].hex
    var profile: ProfileChoice
    /// Space.theme, edited by Theming's picker when installed.
    var theme: JSONText?

    var isValid: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        if case .new(let name) = profile { return !name.trimmingCharacters(in: .whitespaces).isEmpty }
        return true
    }
}

/// Spaces and profiles: creating, editing, deleting and switching.
@MainActor
@Observable
final class SpacesController {
    static let colorsKey = "spaces.colors"

    let tabs: TabManager
    /// Space id → colour hex. Kept in settings (Space.theme belongs to Theming).
    private(set) var colors: [String: String] = [:]

    init(tabs: TabManager) {
        self.tabs = tabs
    }

    var spaces: [Space] { tabs.spaces }
    var profiles: [Profile] { tabs.profileList }

    func load() async {
        colors = (try? await tabs.store.setting(Self.colorsKey, as: [String: String].self)) ?? [:]
    }

    func color(of space: Space) -> SpaceColor {
        let hex = colors[space.id.rawValue]
        return SpaceColor.palette.first { $0.hex == hex }
            ?? hex.map { SpaceColor(name: "Custom", hex: $0) }
            ?? SpaceColor.palette[(spaces.firstIndex(of: space) ?? 0) % SpaceColor.palette.count]
    }

    /// The space's theme accent (Theming), else its colour. Views redraw on `Palette.didChange`.
    func tint(of space: Space) -> Color {
        if let accent = Palette.spaceAccents[space.id.rawValue] { return Color(nsColor: accent.nsColor) }
        return color(of: space).color
    }

    /// Spaces that use a profile.
    func spaces(using profile: ProfileID) -> [Space] {
        spaces.filter { $0.profileID == profile }
    }

    // MARK: Switching

    func switchTo(_ id: SpaceID) async {
        guard id != tabs.activeSpaceID else { return }
        await tabs.switchToSpace(id)
    }

    /// Ctrl+1…9: the nth space (9 is the last).
    func switchTo(number: Int) async {
        guard !spaces.isEmpty else { return }
        let index = number == 9 ? spaces.count - 1 : number - 1
        guard spaces.indices.contains(index) else { return }
        await switchTo(spaces[index].id)
    }

    func switchBy(_ offset: Int) async {
        guard let target = tabs.adjacentSpace(offset) else { return }
        await switchTo(target)
    }

    // MARK: Editing

    func draft(for space: Space?) -> SpaceDraft {
        guard let space else {
            let fallback = tabs.activeSpace?.profileID ?? profiles.first?.id ?? ProfileID("default")
            let used = Set(colors.values)
            let color = SpaceColor.palette.first { !used.contains($0.hex) } ?? SpaceColor.palette[0]
            return SpaceDraft(name: "", icon: "", colorHex: color.hex, profile: .existing(fallback))
        }
        return SpaceDraft(name: space.name, icon: space.icon ?? "", colorHex: color(of: space).hex,
                          profile: .existing(space.profileID), theme: space.theme)
    }

    private func resolveProfile(_ choice: SpaceDraft.ProfileChoice) async throws -> ProfileID {
        switch choice {
        case .existing(let id): return id
        case .new(let name): return try await tabs.store.createProfile(name: name.trimmingCharacters(in: .whitespaces)).id
        }
    }

    /// Creates a space after the active one and switches to it.
    @discardableResult
    func create(_ draft: SpaceDraft) async throws -> Space {
        let profile = try await resolveProfile(draft.profile)
        let placement: Placement<SpaceID> = tabs.activeSpaceID.map { .after($0) } ?? .bottom
        let icon = draft.icon.trimmingCharacters(in: .whitespaces)
        let space = try await tabs.store.createSpace(name: draft.name.trimmingCharacters(in: .whitespaces),
                                                     icon: icon.isEmpty ? nil : icon, profileID: profile,
                                                     placement: placement)
        try await setColor(draft.colorHex, for: space.id)
        if let theme = draft.theme { try await tabs.store.updateSpace(space.id) { $0.theme = theme } }
        for _ in 0..<50 where !tabs.spaces.contains(where: { $0.id == space.id }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await tabs.switchToSpace(space.id)
        return space
    }

    /// Saves a space's name, icon, colour and profile. Changing the profile
    /// reloads its open tabs in the new one.
    func update(_ id: SpaceID, with draft: SpaceDraft) async throws {
        let profile = try await resolveProfile(draft.profile)
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        let icon = draft.icon.trimmingCharacters(in: .whitespaces)
        try await tabs.store.updateSpace(id) { space in
            space.name = name
            space.icon = icon.isEmpty ? nil : icon
            space.profileID = profile
            space.theme = draft.theme
        }
        try await setColor(draft.colorHex, for: id)
    }

    private func setColor(_ hex: String, for id: SpaceID) async throws {
        await load()  // another feature (the importer) may have added colours since
        colors[id.rawValue] = hex
        try await tabs.store.setSetting(Self.colorsKey, to: colors)
    }

    /// Deletes a space, archiving its tabs into a neighbouring space.
    func delete(_ id: SpaceID) async throws {
        guard spaces.count > 1, let index = spaces.firstIndex(where: { $0.id == id }) else {
            throw BrowserStoreError.lastSpace
        }
        let fallback = spaces[index == 0 ? 1 : index - 1].id
        try await tabs.deleteSpace(id, archivingInto: fallback)
        await load()
        colors[id.rawValue] = nil
        try? await tabs.store.setSetting(Self.colorsKey, to: colors)
    }

    // MARK: Profiles

    func renameProfile(_ id: ProfileID, to name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        try await tabs.store.renameProfile(id, to: trimmed)
    }

    func canDelete(_ profile: ProfileID) -> Bool {
        profiles.count > 1 && spaces(using: profile).isEmpty
    }

    func deleteProfile(_ id: ProfileID) async throws {
        guard canDelete(id) else { throw BrowserStoreError.invalidMove("profile \(id) is in use") }
        try await tabs.deleteProfile(id)
    }
}
