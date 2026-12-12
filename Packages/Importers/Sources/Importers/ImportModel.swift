import Foundation

/// The browsers Keystone imports from.
public enum BrowserKind: String, CaseIterable, Sendable, Codable {
    case arc, zen, chrome

    public var name: String {
        switch self {
        case .arc: "Arc"
        case .zen: "Zen"
        case .chrome: "Google Chrome"
        }
    }
}

/// A page from another browser.
public struct ImportedLink: Equatable, Sendable {
    public var url: String
    public var title: String
    public var faviconURL: String?

    public init(url: String, title: String, faviconURL: String? = nil) {
        self.url = url
        self.title = title
        self.faviconURL = faviconURL
    }

    /// Only web pages are imported (not about:, chrome:, place: or file: pages).
    static func isImportable(_ url: String) -> Bool {
        let lower = url.lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://")
    }
}

/// A pinned tab or a folder of them (folders nest).
public indirect enum ImportedNode: Equatable, Sendable {
    case link(ImportedLink)
    case folder(title: String, children: [ImportedNode])

    var linkCount: Int {
        switch self {
        case .link: 1
        case let .folder(_, children): children.reduce(0) { $0 + $1.linkCount }
        }
    }

    var folderCount: Int {
        switch self {
        case .link: 0
        case let .folder(_, children): 1 + children.reduce(0) { $0 + $1.folderCount }
        }
    }
}

/// A space (Arc space, Zen workspace) with its pinned tabs and folders, and its open tabs.
public struct ImportedSpace: Equatable, Sendable, Identifiable {
    /// The source browser's id for the space.
    public var id: String
    public var name: String
    /// An emoji or short text, if the space had one.
    public var icon: String?
    /// "#RRGGBB", if the space had a colour.
    public var colorHex: String?
    public var pinned: [ImportedNode]
    /// Unpinned tabs; they go to Today.
    public var today: [ImportedLink]

    public init(id: String, name: String, icon: String? = nil, colorHex: String? = nil, pinned: [ImportedNode] = [],
                today: [ImportedLink] = []) {
        self.id = id
        self.name = name
        self.icon = icon
        self.colorHex = colorHex
        self.pinned = pinned
        self.today = today
    }

    public var pinnedTabCount: Int { pinned.reduce(0) { $0 + $1.linkCount } }
    public var folderCount: Int { pinned.reduce(0) { $0 + $1.folderCount } }
}

/// One URL from another browser's history.
public struct ImportedVisit: Equatable, Sendable {
    public var url: String
    public var title: String
    public var visitedAt: Date
    public var visitCount: Int

    public init(url: String, title: String, visitedAt: Date, visitCount: Int) {
        self.url = url
        self.title = title
        self.visitedAt = visitedAt
        self.visitCount = max(visitCount, 1)
    }
}

/// Everything read from one browser profile, before anything is written.
public struct BrowserImport: Equatable, Sendable {
    public var kind: BrowserKind
    public var spaces: [ImportedSpace] = []
    public var favorites: [ImportedLink] = []
    public var bookmarks: [ImportedNode] = []
    public var history: [ImportedVisit] = []
    /// Things that could not be read, shown in the preview.
    public var warnings: [String] = []

    public init(kind: BrowserKind, spaces: [ImportedSpace] = [], favorites: [ImportedLink] = [],
                bookmarks: [ImportedNode] = [], history: [ImportedVisit] = [], warnings: [String] = []) {
        self.kind = kind
        self.spaces = spaces
        self.favorites = favorites
        self.bookmarks = bookmarks
        self.history = history
        self.warnings = warnings
    }

    public var bookmarkCount: Int { bookmarks.reduce(0) { $0 + $1.linkCount } }
    public var isEmpty: Bool { spaces.isEmpty && favorites.isEmpty && bookmarks.isEmpty && history.isEmpty }
}

/// Colours in other browsers' files come in several shapes; this finds the first one.
enum ColorSearch {
    /// "#RRGGBB" from the first colour found anywhere in `value`: a dictionary with
    /// red/green/blue (0...1 or 0...255), an array of three numbers (0...255), or a hex string.
    static func firstHex(in value: Any?, depth: Int = 0) -> String? {
        guard depth < 12, let value else { return nil }
        if let dict = value as? [String: Any] {
            if let red = number(dict["red"]), let green = number(dict["green"]), let blue = number(dict["blue"]) {
                return hex([red, green, blue])
            }
            for key in dict.keys.sorted() {
                if let found = firstHex(in: dict[key], depth: depth + 1) { return found }
            }
        } else if let array = value as? [Any] {
            let numbers = array.compactMap(number)
            if array.count == 3 || array.count == 4, numbers.count == array.count { return hex(Array(numbers.prefix(3))) }
            for child in array {
                if let found = firstHex(in: child, depth: depth + 1) { return found }
            }
        } else if let string = value as? String, string.hasPrefix("#"), string.count == 7,
                  string.dropFirst().allSatisfy(\.isHexDigit) {
            return string.uppercased()
        }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        // JSON booleans are NSNumbers too; `is Bool` would also match 0 and 1.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    private static func hex(_ components: [Double]) -> String {
        let scaled = components.allSatisfy { $0 <= 1 } ? components.map { $0 * 255 } : components
        return "#" + scaled.map { String(format: "%02X", Int(min(max($0, 0), 255).rounded())) }.joined()
    }
}
