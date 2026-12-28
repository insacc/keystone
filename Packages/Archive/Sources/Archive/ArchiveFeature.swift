import AppShell
import BrowserCore
import SwiftUI

/// Auto-archive of idle Today tabs, the archive browser (Library), archived
/// tabs in the command bar, and per-space archive settings.
@MainActor
public struct ArchiveFeature: KeystoneFeature {
    public static let id = "archive"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        let components = ArchiveComponents(tabs: shell.tabManager)
        components.install(in: registry)
        components.archiver.start()
    }
}

/// Everything the feature owns for one shell; kept alive by the closures it installs.
@MainActor
final class ArchiveComponents {
    let tabs: TabManager
    let archiver: AutoArchiver
    /// The Library section's state, kept between visits.
    let model: ArchiveModel
    static let librarySectionID = "archive"

    init(tabs: TabManager) {
        self.tabs = tabs
        archiver = AutoArchiver(tabs: tabs)
        model = ArchiveModel(tabs: tabs)
    }

    func install(in registry: FeatureRegistry) {
        registry.keepAlive(self)
        let model = model
        registry.library.register(LibrarySection(id: Self.librarySectionID, title: ArchiveLibraryText.title,
                                                 icon: "archivebox", order: 40) { ArchiveView(model: model) })
        registry.commands.register(Command(id: "archive.show", title: "Show Archive", keywords: ["archived", "closed", "library"],
                                           menu: .history, menuGroup: 2,
                                           action: { [weak registry] in registry?.library.show(Self.librarySectionID) }))
        // The sidebar's Library button: the last section used, else the archive.
        registry.commands.register(Command(id: "library.show", title: "Library", keywords: ["archive"],
                                           action: { [weak registry] in
                                               guard let library = registry?.library else { return }
                                               library.show(library.selectedID ?? Self.librarySectionID)
                                           }))
        let tabs = tabs
        let archiver = archiver
        registry.settingsPanes.register(SettingsSection(id: "archive", tab: .profiles, title: "Auto-Archive", icon: "archivebox",
                                                        order: 20, footer: ArchiveSettingsText.footer) {
            ArchiveSettingsView(tabs: tabs, archiver: archiver)
        })
        registry.commandBarProviders.register(CommandBarProvider(id: "archive", title: "Archived", order: 10) { [weak self] in
            await self?.commandBarItems() ?? []
        })
    }

    /// Recent archive entries for the command bar; choosing one restores it.
    func commandBarItems() async -> [CommandBarItem] {
        let entries = (try? await tabs.store.archiveEntries(limit: 500)) ?? []
        let names = Dictionary(uniqueKeysWithValues: tabs.spaces.map { ($0.id, $0.name) })
        let tabs = tabs
        return entries.map { entry in
            CommandBarItem(id: entry.id.rawValue, title: entry.title.isEmpty ? entry.url : entry.title,
                           subtitle: [entry.url, names[entry.spaceID]].compactMap { $0 }.joined(separator: " · "),
                           icon: "archivebox", url: entry.url, date: entry.archivedAt) {
                Task {
                    guard let item = try? await tabs.store.restore(entry.id) else { return }
                    await tabs.activate(item.id)
                }
            }
        }
    }
}
