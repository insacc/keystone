import Foundation
import Observation

/// State behind Settings › Remote Control and the URL bar badge. Changes are
/// saved at once and reach Chromium the next time Keystone opens.
@MainActor
@Observable
final class RemoteControlController {
    private(set) var settings: RemoteControlSettings
    private(set) var errorMessage: String?
    /// The port Chromium opened at launch, `nil` when remote control is off in this run.
    let runningPort: Int?

    private let store: RemoteControlStore

    /// `runningPort`: the port `main.swift` handed the engine, from the same store.
    init(store: RemoteControlStore, runningPort: Int?) {
        self.store = store
        settings = store.load()
        self.runningPort = runningPort
    }

    var isRunning: Bool { runningPort != nil }

    /// The saved settings differ from what Chromium is running.
    var needsRestart: Bool { settings.launchPort != runningPort }

    func setEnabled(_ enabled: Bool) {
        var updated = settings
        updated.isEnabled = enabled
        save(updated)
    }

    /// Returns whether `port` was usable and saved.
    @discardableResult
    func setPort(_ port: Int) -> Bool {
        guard RemoteControlSettings.allowedPorts.contains(port) else {
            let range = RemoteControlSettings.allowedPorts
            errorMessage = "Choose a port from \(range.lowerBound) to \(range.upperBound)."
            return false
        }
        var updated = settings
        updated.port = port
        return save(updated)
    }

    func resetPort() {
        setPort(RemoteControlSettings.defaultPort)
    }

    /// Shows the new settings only once they are on disk.
    @discardableResult
    private func save(_ updated: RemoteControlSettings) -> Bool {
        errorMessage = nil
        do {
            try store.save(updated)
            settings = updated
            return true
        } catch {
            errorMessage = "Your changes couldn't be saved: \(error.localizedDescription)"
            return false
        }
    }
}
