import AppShell
import BrowserCore
import Observation
import SwiftUI

/// Air Traffic Control: rules that send links from other apps (and, if
/// enabled, links clicked in another space) to a chosen space or a Quick Window.
@MainActor
public struct RoutingFeature: KeystoneFeature {
    public static let id = "routing"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        guard let shell = registry.shell else { return }
        RoutingComponents(controller: RoutingController(tabs: shell.tabManager)).install(in: registry)
    }
}

/// Kept alive by the closures it installs.
@MainActor
final class RoutingComponents {
    let controller: RoutingController
    private weak var registry: FeatureRegistry?
    private var spaceCommands: [String] = []

    init(controller: RoutingController) {
        self.controller = controller
    }

    func install(in registry: FeatureRegistry) {
        registry.keepAlive(self)
        self.registry = registry
        controller.install(router: registry.externalLinks)
        let controller = controller
        registry.settingsPanes.register(SettingsSection(id: "routing", tab: .links, title: "Air Traffic Control",
                                                        icon: "airplane", order: 0) { [self] in
            _ = self  // the section keeps these components (and the space commands) alive
            return RoutingSettingsView(controller: controller)
        })
        updateSpaceCommands()
        observeSpaces()
    }

    /// One "Always Open <site> in <Space>" command per space.
    func updateSpaceCommands() {
        guard let registry else { return }
        let tabs = controller.tabs
        let controller = controller
        var ids: [String] = []
        for space in tabs.spaces {
            let id = "routing.always.\(space.id.rawValue)"
            ids.append(id)
            registry.commands.register(Command(
                id: id, title: "Always Open Current Site in \(space.name)",
                keywords: ["air traffic control", "route", "rule", "always open"],
                isEnabled: { tabs.activeTab?.state.url?.host() != nil },
                action: { Task { await controller.alwaysOpenCurrentSite(in: space.id) } }))
        }
        for stale in spaceCommands where !ids.contains(stale) { registry.commands.unregister(stale) }
        spaceCommands = ids
    }

    private func observeSpaces() {
        withObservationTracking {
            _ = controller.tabs.spaces
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateSpaceCommands()
                self?.observeSpaces()
            }
        }
    }
}
