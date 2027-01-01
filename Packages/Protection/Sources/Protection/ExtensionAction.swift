import Foundation

struct ExtensionAction: Identifiable, Sendable, Equatable {
    enum Popup: Sendable, Equatable {
        case none
        case unavailable
        case page(URL)
    }

    let id: String
    let title: String
    let icon: Data?
    let popup: Popup

    static func discover(in library: ExtensionLibrary, snapshot: [InstalledExtension]) -> [Self] {
        var seen = Set<String>()
        return library.eligible(snapshot).compactMap { item in
            guard let manifest = try? ExtensionManifest(folder: library.folder(for: item)),
                  manifest.version == item.version, let action = manifest.action(for: item),
                  seen.insert(item.id).inserted else { return nil }
            return action
        }
    }
}
