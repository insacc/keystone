import AppKit
import AppShell
import BrowserCore
import DesignSystem

/// Command bar (⌘T / ⌘L), history window and the commands that go with them.
@MainActor
public struct CommandBarFeature: KeystoneFeature {
    public static let id = "command-bar"

    public init() {}

    public func register(in registry: FeatureRegistry) {
        let presenter = CommandBarPresenter(registry: registry)
        let commands: [Command] = [
            // Same ids as AppShell's built-ins, so these replace them.
            Command(id: "tab.new", title: "New Tab", keywords: ["open", "search"], shortcut: KeyboardShortcut("t"),
                    menu: .file) { presenter.show(.newTab) },
            Command(id: "address.focus", title: "Open Location…", keywords: ["url", "address", "edit"],
                    shortcut: KeyboardShortcut("l"), menu: .file) { presenter.show(.currentTab) },
            Command(id: "tab.reopen", title: "Reopen Closed Tab", keywords: ["undo close", "restore"],
                    shortcut: KeyboardShortcut("t", modifiers: [.command, .shift]), menu: .file, menuGroup: 1) {
                Task { await presenter.reopenClosedTab() }
            },
            Command(id: "history.show", title: "Open History", keywords: ["visited", "past"],
                    shortcut: KeyboardShortcut("y"), menu: .history, menuGroup: 1) { presenter.showHistory() },
        ]
        commands.forEach(registry.commands.register)
    }
}

/// Owns the command bar panel and the history window for the running shell.
@MainActor
final class CommandBarPresenter {
    static let overlayID = "commandbar.panel"

    private weak var registry: FeatureRegistry?
    private var model: CommandBarModel?
    private var history: HistoryWindowController?

    init(registry: FeatureRegistry) {
        self.registry = registry
    }

    var tabs: TabManager? { registry?.shell?.tabManager }

    func show(_ mode: CommandBarModel.Mode) {
        guard let registry, let tabs else { return }
        let model = self.model ?? CommandBarModel(tabs: tabs, commands: registry.commands,
                                                  providers: registry.commandBarProviders)
        self.model = model
        let overlays = registry.overlays
        model.onClose = { overlays.hide(Self.overlayID) }
        Task {
            await model.prepare(mode)
            overlays.show(Self.overlayID,
                          at: .windowCentered(size: CGSize(width: CommandBarView.width + 48,
                                                           height: CommandBarView.maxHeight + 40), top: 70),
                          options: .init(takesFocus: true, dismissOnOutsideClick: true, cornerRadius: CornerRadius.none,
                                         hasShadow: false)) {
                CommandBarView(model: model)
            }
        }
    }

    /// Restores the most recently closed or cleared tab, in any space, into its
    /// original space (switching there). Idle tabs archived automatically are skipped.
    func reopenClosedTab() async {
        guard let tabs else { return }
        await Self.reopenClosedTab(tabs)
    }

    static func reopenClosedTab(_ tabs: TabManager) async {
        let entries = (try? await tabs.store.archiveEntries(limit: 50)) ?? []
        guard let last = entries.filter({ $0.reason != .auto }).max(by: { $0.archivedAt < $1.archivedAt }),
              let item = try? await tabs.store.restore(last.id) else { return }
        await tabs.activate(item.id)
    }

    func showHistory() {
        guard let tabs else { return }
        let controller = history ?? HistoryWindowController(tabs: tabs)
        history = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        Task { await controller.model.reload() }
    }
}
