import Foundation
import Observation

/// State behind the Extensions settings pane. Changes are saved at once and
/// reach Chromium the next time Keystone opens.
@MainActor
@Observable
final class ExtensionsController {
    private(set) var extensions: [InstalledExtension]
    private(set) var isInstalling = false
    private(set) var errorMessage: String?

    private(set) var actions: [ExtensionAction] = []
    private(set) var discovery: Task<Void, Never>?
    private let library: ExtensionLibrary
    private let package: ExtensionPackage
    /// Enabled versions by id when the app started: what Chromium is running.
    private let running: [String: String]

    init(library: ExtensionLibrary, package: ExtensionPackage) {
        self.library = library
        self.package = package
        let saved = library.load()
        extensions = saved
        running = Self.enabledVersions(saved)
        discovery = Task { [weak self] in
            let loaded = await Task.detached { ExtensionAction.discover(in: library, snapshot: saved) }.value
            self?.actions = loaded
        }
    }

    /// The saved list differs from what Chromium loaded at launch.
    var needsRestart: Bool { Self.enabledVersions(extensions) != running }

    /// In the saved list and turned on.
    func isAdded(_ id: String) -> Bool {
        extensions.contains { $0.id == id && $0.isEnabled }
    }

    /// Installs from a Web Store link or id. One already in the list is updated
    /// and turned on. Returns whether it worked.
    @discardableResult
    func add(_ input: String) async -> Bool {
        guard !isInstalling else { return false }
        errorMessage = nil
        guard let id = ExtensionPackage.identifier(from: input) else {
            errorMessage = ExtensionError.invalidIdentifier.localizedDescription
            return false
        }
        isInstalling = true
        defer { isInstalling = false }
        do {
            let installed = try await package.install(id: id)
            var updated = extensions  // read after the download: it may have changed meanwhile
            if let index = updated.firstIndex(where: { $0.id == id }) {
                updated[index] = installed
            } else {
                updated.append(installed)
            }
            return save(updated)
        } catch let error as ExtensionError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = "This extension couldn't be installed: \(error.localizedDescription)"
        }
        return false
    }

    func setEnabled(_ enabled: Bool, for item: InstalledExtension) {
        errorMessage = nil
        guard let index = extensions.firstIndex(where: { $0.id == item.id }) else { return }
        var updated = extensions
        updated[index].isEnabled = enabled
        save(updated)
    }

    /// Takes it off the list; `ExtensionLibrary.prepareForLaunch()` deletes its files.
    func remove(_ item: InstalledExtension) {
        errorMessage = nil
        save(extensions.filter { $0.id != item.id })
    }

    /// Shows the new list only once it is on disk.
    @discardableResult
    private func save(_ updated: [InstalledExtension]) -> Bool {
        do {
            try library.save(updated)
            extensions = updated
            return true
        } catch {
            errorMessage = "Your changes couldn't be saved: \(error.localizedDescription)"
            return false
        }
    }

    private static func enabledVersions(_ extensions: [InstalledExtension]) -> [String: String] {
        Dictionary(extensions.filter(\.isEnabled).map { ($0.id, $0.version) }, uniquingKeysWith: { _, last in last })
    }
}
