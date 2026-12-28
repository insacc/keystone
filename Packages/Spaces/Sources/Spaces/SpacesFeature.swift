import AppKit
import AppShell
import BrowserCore
import SwiftUI

/// Spaces and profiles: the space switcher, create / edit / delete sheets,
/// keyboard and swipe switching, Move to Space, and the Profiles settings pane.
@MainActor
public struct SpacesFeature: KeystoneFeature {
    public static let id = "spaces"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        let spaces = SpacesComponents(shell: shell)
        spaces.install(in: registry)
    }
}

/// Everything the feature owns for one shell; kept alive by the closures it installs.
@MainActor
final class SpacesComponents {
    let shell: Shell?
    let tabs: TabManager
    let controller: SpacesController
    let swipe: SpaceSwipe?
    weak var registry: FeatureRegistry?
    /// Replaced in tests: asks before deleting (space or profile).
    var confirm: @MainActor (_ message: String, _ detail: String, _ button: String) -> Bool = SpacesComponents.alert
    private var sheetWindow: NSWindow?
    private var registeredSpaceCommands: [String] = []

    init(shell: Shell) {
        self.shell = shell
        tabs = shell.tabManager
        controller = SpacesController(tabs: shell.tabManager)
        swipe = SpaceSwipe(shell: shell, controller: controller)
    }

    func install(in registry: FeatureRegistry) {
        registry.keepAlive(self)
        self.registry = registry
        let controller = controller
        // Handlers hold the feature weakly; the view builders capture only them.
        let edit: (Space) -> Void = { [weak self] space in self?.showSheet(editing: space) }
        let delete: (Space) -> Void = { [weak self] space in self?.confirmDelete(space) }
        let deleteProfile: (Profile) -> Bool = { [weak self] profile in
            self?.confirm("Delete the profile \u{201C}\(profile.name)\u{201D}?",
                          "Its cookies, logins, history storage and site data are removed. This cannot be undone.",
                          "Delete") ?? false
        }
        registry.sidebarSections.register(SidebarSection(id: "spaces.switcher", placement: .bottomBar, order: 50) {
            SpaceSwitcher(controller: controller, edit: edit, delete: delete)
        })
        let open: (Space) -> Void = { [weak registry] space in
            Task {
                await controller.switchTo(space.id)
                // The active space may not have changed; the Library closes either way.
                registry?.library.close()
            }
        }
        let create: () -> Void = { [weak self] in self?.showSheet(editing: nil) }
        registry.library.register(LibrarySection(id: "spaces", title: SpacesLibraryText.title, icon: "square.stack", order: 30) {
            SpacesLibraryView(controller: controller, open: open, edit: edit, delete: delete, create: create)
        })
        registry.settingsPanes.register(SettingsSection(id: "profiles", tab: .profiles, title: "Profiles", icon: "person.2",
                                                        order: 0, footer: ProfilesSettingsView.footer) {
            ProfilesSettingsView(controller: controller, confirmDelete: deleteProfile)
        })
        registerCommands(in: registry)
        refreshSpaceCommands()
        observeSpaces()
        swipe?.install()
        Task { await controller.load() }
    }

    // MARK: Commands

    private func registerCommands(in registry: FeatureRegistry) {
        let menu = MenuLocation.custom("Spaces")
        let controller = controller
        let tabs = tabs
        registry.commands.register(Command(id: "space.new", title: "New Space…", keywords: ["create", "space"],
                                           menu: menu, menuGroup: 0) { [weak self] in self?.showSheet(editing: nil) })
        registry.commands.register(Command(id: "space.edit", title: "Edit Space…", keywords: ["rename", "icon", "colour"],
                                           menu: menu, menuGroup: 0,
                                           isEnabled: { tabs.activeSpace != nil },
                                           action: { [weak self] in self?.showSheet(editing: tabs.activeSpace) }))
        registry.commands.register(Command(id: "space.delete", title: "Delete Space…", menu: menu, menuGroup: 0,
                                           isEnabled: { tabs.spaces.count > 1 },
                                           action: { [weak self] in
                                               if let space = tabs.activeSpace { self?.confirmDelete(space) }
                                           }))
        registry.commands.register(Command(id: "space.next", title: "Next Space",
                                           shortcut: KeyboardShortcut(Self.rightArrow, modifiers: [.command, .option]),
                                           menu: menu, menuGroup: 1,
                                           isEnabled: { tabs.adjacentSpace(1) != nil },
                                           action: { Task { await controller.switchBy(1) } }))
        registry.commands.register(Command(id: "space.previous", title: "Previous Space",
                                           shortcut: KeyboardShortcut(Self.leftArrow, modifiers: [.command, .option]),
                                           menu: menu, menuGroup: 1,
                                           isEnabled: { tabs.adjacentSpace(-1) != nil },
                                           action: { Task { await controller.switchBy(-1) } }))
    }

    static let leftArrow = String(Character(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!))
    static let rightArrow = String(Character(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!))

    /// Ctrl+1…9 switch and "Move Tab to …" commands follow the spaces' names.
    func refreshSpaceCommands() {
        guard let registry else { return }
        let controller = controller
        let tabs = tabs
        let spaces = controller.spaces
        var ids: [String] = []
        for number in 1...9 {
            let index = number == 9 ? spaces.count - 1 : number - 1
            let name = spaces.indices.contains(index) ? spaces[index].name : "Space \(number)"
            let id = "space.switch.\(number)"
            ids.append(id)
            registry.commands.register(Command(id: id, title: number == 9 ? "Last Space (\(name))" : "Switch to \(name)",
                                               keywords: ["space", "switch"],
                                               shortcut: KeyboardShortcut("\(number)", modifiers: [.control]),
                                               menu: .custom("Spaces"), menuGroup: 2,
                                               isEnabled: { spaces.indices.contains(index) && spaces.count > 1 },
                                               action: { Task { await controller.switchTo(number: number) } }))
        }
        for space in spaces {
            let id = "space.moveTab.\(space.id.rawValue)"
            ids.append(id)
            registry.commands.register(Command(id: id, title: "Move Tab to \(space.name)",
                                               keywords: ["space", "move", "send"],
                                               isEnabled: {
                                                   guard let item = tabs.activeItemID.flatMap(tabs.item) else { return false }
                                                   return item.spaceID != space.id && !tabs.isFavoriteSession(item.id)
                                               },
                                               action: { [weak self] in Task { await self?.moveActiveTab(to: space) } }))
        }
        for stale in registeredSpaceCommands where !ids.contains(stale) { registry.commands.unregister(stale) }
        registeredSpaceCommands = ids
    }

    private func observeSpaces() {
        withObservationTracking {
            _ = tabs.spaces
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshSpaceCommands()
                self?.observeSpaces()
            }
        }
    }

    // MARK: Actions

    /// Moves the active tab, warning when the target space uses another profile.
    func moveActiveTab(to space: Space) async {
        guard let id = tabs.activeItemID else { return }
        if tabs.moveChangesProfile(id, to: space.id) {
            guard confirm("Move to \u{201C}\(space.name)\u{201D}?",
                          "That space uses a different profile. The page will reload there and you may be signed out.",
                          "Move") else { return }
        }
        await tabs.moveToSpace(id, space.id)
    }

    func confirmDelete(_ space: Space) {
        guard controller.spaces.count > 1,
              confirm("Delete the space \u{201C}\(space.name)\u{201D}?",
                      "Its tabs move to the archive, where you can still find and restore them.", "Delete")
        else { return }
        Task {
            do {
                try await controller.delete(space.id)
            } catch {
                NSLog("Spaces: cannot delete \(space.id): \(error)")
            }
        }
    }

    func showSheet(editing space: Space?) {
        guard let window = shell?.windowController?.window, sheetWindow == nil else { return }
        let controller = controller
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let close: () -> Void = { [weak self, weak window, weak sheet] in
            if let sheet { window?.endSheet(sheet) }
            self?.sheetWindow = nil
        }
        let view = SpaceSheet(draft: controller.draft(for: space), title: space == nil ? "New Space" : "Edit Space",
                              profiles: controller.profiles,
                              save: { draft in
                                  Task {
                                      do {
                                          if let space {
                                              try await controller.update(space.id, with: draft)
                                          } else {
                                              try await controller.create(draft)
                                          }
                                      } catch {
                                          NSLog("Spaces: cannot save space: \(error)")
                                      }
                                      close()
                                  }
                              },
                              cancel: close,
                              themeEditor: shell?.registry.spaceThemeEditor)
        sheet.contentViewController = NSHostingController(rootView: view)
        sheetWindow = sheet
        window.beginSheet(sheet)
    }

    static func alert(_ message: String, _ detail: String, _ button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
