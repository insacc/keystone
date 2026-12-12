import Foundation

/// A browser profile Keystone can import from.
public struct BrowserSource: Hashable, Sendable, Identifiable {
    public var kind: BrowserKind
    /// "Default", "Profile 1", "Default (release)", or a folder's name.
    public var profile: String
    /// The profile folder (Chrome, Zen) or Arc's application-support folder.
    public var folder: URL

    public var id: String { "\(kind.rawValue):\(folder.path)" }
    public var title: String { profile == "Default" ? kind.name : "\(kind.name) – \(profile)" }

    public init(kind: BrowserKind, profile: String, folder: URL) {
        self.kind = kind
        self.profile = profile
        self.folder = folder
    }
}

/// Finds browsers' data on this Mac, and reads it.
public struct BrowserSources: Sendable {
    /// The user's home (a fixture folder in tests).
    public var home: URL
    /// The most history entries read from one profile.
    public var historyLimit = 100_000

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    private var support: URL { home.appendingPathComponent("Library/Application Support") }

    /// Every profile found: Arc first, then Zen, then Chrome.
    public func available() -> [BrowserSource] {
        let manager = FileManager.default
        var sources: [BrowserSource] = []
        let arc = support.appendingPathComponent("Arc")
        if manager.fileExists(atPath: arc.appendingPathComponent("StorableSidebar.json").path)
            || manager.fileExists(atPath: arc.appendingPathComponent("User Data/Default/History").path) {
            sources.append(BrowserSource(kind: .arc, profile: "Default", folder: arc))
        }
        let zen = support.appendingPathComponent("zen/Profiles")
        for folder in subfolders(of: zen) where Self.kind(ofFolder: folder) == .zen {
            let name = folder.lastPathComponent
            let profile = name.split(separator: ".", maxSplits: 1).last.map(String.init) ?? name
            sources.append(BrowserSource(kind: .zen, profile: profile, folder: folder))
        }
        let chrome = support.appendingPathComponent("Google/Chrome")
        for folder in subfolders(of: chrome) where Self.kind(ofFolder: folder) == .chrome {
            sources.append(BrowserSource(kind: .chrome, profile: folder.lastPathComponent, folder: folder))
        }
        return sources
    }

    /// What a folder the user picked holds, judged by its files.
    public static func kind(ofFolder folder: URL) -> BrowserKind? {
        let manager = FileManager.default
        func has(_ name: String) -> Bool { manager.fileExists(atPath: folder.appendingPathComponent(name).path) }
        if has("StorableSidebar.json") { return .arc }
        if has("zen-sessions.jsonlz4") || has("places.sqlite") { return .zen }
        if has("Bookmarks") || has("History") { return .chrome }
        return nil
    }

    private func subfolders(of folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().map { folder.appendingPathComponent($0) }
    }

    // MARK: Reading

    /// Reads a profile without changing anything. Parts that fail become warnings.
    public func read(_ source: BrowserSource) -> BrowserImport {
        var result = BrowserImport(kind: source.kind)
        var warnings: [String] = []
        let folder = source.folder
        let sidebar: (spaces: [ImportedSpace], favorites: [ImportedLink])?
        let profile: URL
        switch source.kind {
        case .arc:
            let file = folder.appendingPathComponent("StorableSidebar.json")
            sidebar = exists(file) ? attempt("Arc's sidebar", &warnings) { try ArcSidebarReader.read(Data(contentsOf: file)) } : nil
            // Arc's Chromium profile; a picked folder may hold its files directly.
            let arcProfile = folder.appendingPathComponent("User Data/Default")
            profile = exists(arcProfile) ? arcProfile : folder
        case .chrome:
            sidebar = nil
            profile = folder
        case .zen:
            let file = folder.appendingPathComponent("zen-sessions.jsonlz4")
            sidebar = exists(file) ? attempt("Zen's spaces", &warnings) {
                try ZenSessionReader.read(MozLZ4.decode(Data(contentsOf: file)))
            } : nil
            profile = folder
        }
        result.spaces = sidebar?.spaces ?? []
        result.favorites = sidebar?.favorites ?? []

        let limit = historyLimit
        if source.kind == .zen {
            let places = profile.appendingPathComponent("places.sqlite")
            if exists(places) {
                result.bookmarks = attempt("bookmarks", &warnings) { try FirefoxPlacesReader.bookmarks(databaseAt: places) } ?? []
                result.history = attempt("history", &warnings) {
                    try FirefoxPlacesReader.history(databaseAt: places, limit: limit)
                } ?? []
            }
        } else {
            let bookmarks = profile.appendingPathComponent("Bookmarks")
            if exists(bookmarks) {
                result.bookmarks = attempt("bookmarks", &warnings) { try ChromiumReader.bookmarks(from: Data(contentsOf: bookmarks)) }
                    ?? []
            }
            let history = profile.appendingPathComponent("History")
            if exists(history) {
                result.history = attempt("history", &warnings) { try ChromiumReader.history(databaseAt: history, limit: limit) }
                    ?? []
            }
        }
        result.warnings = warnings
        return result
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func attempt<Value>(_ what: String, _ warnings: inout [String], _ body: () throws -> Value) -> Value? {
        do {
            return try body()
        } catch {
            warnings.append("Couldn't read \(what): \(error)")
            return nil
        }
    }
}
