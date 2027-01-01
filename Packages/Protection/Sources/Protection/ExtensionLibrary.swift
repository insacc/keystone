import Foundation

/// A Chrome extension the person added. Its files are in `ExtensionLibrary.folder(for:)`.
public struct InstalledExtension: Codable, Sendable, Equatable, Identifiable {
    /// The Chrome Web Store id: 32 letters from a to p.
    public let id: String
    public var name: String
    public var version: String
    public var isEnabled: Bool
}

/// The installed extensions on disk: the list in `extensions.json` and one
/// `<id>/<version>` folder per extension.
///
/// Chromium reads these files for as long as the app runs, so nothing here
/// deletes them except `prepareForLaunch()`, which runs before the engine starts.
public struct ExtensionLibrary: Sendable {
    public let directory: URL

    public init(dataDirectory: URL) {
        directory = dataDirectory.appendingPathComponent("Extensions", isDirectory: true)
    }

    private var listFile: URL { directory.appendingPathComponent("extensions.json") }

    /// The saved list; empty when there is none or it can't be read.
    public func load() -> [InstalledExtension] {
        (try? readList()) ?? []
    }

    public func save(_ extensions: [InstalledExtension]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(extensions).write(to: listFile, options: .atomic)
    }

    public func folder(for item: InstalledExtension) -> URL {
        folder(id: item.id, version: item.version)
    }

    func folder(id: String, version: String) -> URL {
        directory.appendingPathComponent(id, isDirectory: true).appendingPathComponent(version, isDirectory: true)
    }

    /// Deletes removed extensions, old versions and leftovers of interrupted
    /// installs, then returns the folders of the enabled extensions. Call before
    /// the engine starts. An unreadable list deletes nothing and loads nothing.
    public func prepareForLaunch() -> [URL] {
        let extensions: [InstalledExtension]
        do {
            extensions = try readList()
        } catch {
            log("the extension list can't be read, so no extensions are loaded: \(error)")
            return []
        }
        deleteUnlistedFolders(keeping: extensions)
        return eligible(extensions).map(folder(for:))
    }

    func eligible(_ extensions: [InstalledExtension]) -> [InstalledExtension] {
        let folders = extensions.filter { item in
            guard item.isEnabled, item.id.wholeMatch(of: /[a-p]{32}/) != nil,
                  item.version.wholeMatch(of: /[0-9]+(\.[0-9]+){0,3}/) != nil else { return false }
            let manifest = folder(for: item).appendingPathComponent("manifest.json")
            return FileManager.default.fileExists(atPath: manifest.path)
        }
        // Chromium takes the folders as one comma-separated list, with no way to escape a comma.
        if !folders.isEmpty, directory.path.contains(",") {
            log("extensions can't be loaded from a path with a comma: \(directory.path)")
            return []
        }
        return folders
    }

    /// A missing file is an empty list; one that can't be read or decoded throws.
    private func readList() throws -> [InstalledExtension] {
        guard FileManager.default.fileExists(atPath: listFile.path) else { return [] }
        return try JSONDecoder().decode([InstalledExtension].self, from: Data(contentsOf: listFile))
    }

    private func deleteUnlistedFolders(keeping extensions: [InstalledExtension]) {
        let versions = Dictionary(extensions.map { ($0.id, $0.version) }, uniquingKeysWith: { _, last in last })
        for folder in subfolders(of: directory) {
            guard let version = versions[folder.lastPathComponent] else {
                try? FileManager.default.removeItem(at: folder)
                continue
            }
            for old in subfolders(of: folder) where old.lastPathComponent != version {
                try? FileManager.default.removeItem(at: old)
            }
        }
    }

    private func subfolders(of folder: URL) -> [URL] {
        let contents = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
        return (contents ?? []).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("Keystone: \(message)\n".utf8))
    }
}
