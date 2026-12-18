import AppKit
import AppShell
import Sparkle
import SwiftUI

/// Auto-update through Sparkle, for Release builds: the feed (Info.plist's
/// SUFeedURL) is set only in Release, so development builds never replace
/// themselves. Updates are checked every few hours, downloaded in the
/// background and installed when Keystone quits; each one must carry the
/// EdDSA signature matching SUPublicEDKey (scripts/release.sh signs them).
/// A downloaded update is offered as "Restart to Update" (app menu and
/// sidebar) rather than waiting for a quit that may not come for days.
@MainActor
final class Updates: NSObject, SPUUpdaterDelegate {
    private static let commandID = "app.checkForUpdates"
    private static let sidebarSectionID = "app.updateReady"
    /// After this long without Keystone quitting, "Restart to Update" can be pressed again.
    private static let restartRetryDelay: Duration = .seconds(30)

    private let registry: FeatureRegistry
    private let saveState: @MainActor () async -> Void
    private var controller: SPUStandardUpdaterController?
    /// Sparkle's handler that installs the downloaded update now and relaunches.
    private var installUpdateNow: (() -> Void)?
    private var isRestarting = false

    /// Starts the updater and adds "Check for Updates…" to the app menu, or
    /// returns nil when this build has no feed (Debug) or runs the UI tour.
    static func start(in registry: FeatureRegistry,
                      saveState: @escaping @MainActor () async -> Void) -> Updates? {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty,
              UITour.folder == nil else { return nil }
        return Updates(registry: registry, saveState: saveState)
    }

    private init(registry: FeatureRegistry, saveState: @escaping @MainActor () async -> Void) {
        self.registry = registry
        self.saveState = saveState
        super.init()
        // Started after init: Sparkle keeps a weak reference to its delegate, `self`.
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self,
                                                      userDriverDelegate: nil)
        self.controller = controller
        registerCheckCommand()
        controller.startUpdater()
    }

    private func registerCheckCommand() {
        registry.commands.register(Command(
            id: Self.commandID, title: "Check for Updates\u{2026}",
            keywords: ["update", "version", "upgrade"], menu: .app,
            isEnabled: { [weak self] in self?.controller?.updater.canCheckForUpdates ?? false },
            action: { [weak self] in self?.controller?.checkForUpdates(nil) }))
    }

    private func registerRestartCommand() {
        registry.commands.register(Command(
            id: Self.commandID, title: "Restart to Update Keystone",
            keywords: ["update", "version", "upgrade", "restart", "relaunch"], menu: .app,
            isEnabled: { [weak self] in self?.isRestarting == false },
            action: { [weak self] in self?.restartToUpdate() }))
    }

    private func restartToUpdate() {
        guard let installUpdateNow, !isRestarting else { return }
        isRestarting = true
        installUpdateNow()  // Sparkle calls shouldPostponeRelaunchForUpdate (saves state), then quits Keystone.
        Task { [weak self] in
            try? await Task.sleep(for: Self.restartRetryDelay)
            self?.isRestarting = false
        }
    }

    // MARK: SPUUpdaterDelegate

    /// A silently installable update is downloaded: offer to restart now instead of waiting for a quit.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        installUpdateNow = immediateInstallHandler
        registerRestartCommand()
        registry.sidebarSections.register(SidebarSection(id: Self.sidebarSectionID, placement: .bottom,
                                                         order: 80) { [weak self] in
            UpdateReadyView { self?.restartToUpdate() }
        })
        return true
    }

    /// Every Sparkle-driven relaunch (this restart, or "Install and Relaunch" in Sparkle's window)
    /// quits through an Apple quit event, which skips Shell.quit(): save first.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        let saveState = saveState
        Task {
            await saveState()
            installHandler()
        }
        return true
    }
}
