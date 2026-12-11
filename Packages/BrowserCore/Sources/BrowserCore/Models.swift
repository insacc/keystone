import Foundation
import GRDB

/// A browsing profile: its own cookies and site data (`storageDir`, relative to
/// the engine's storage root). Spaces belong to one profile.
public struct Profile: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "profiles"

    public var id: ProfileID
    public var name: String
    public var storageDir: String

    public init(id: ProfileID = ProfileID(), name: String, storageDir: String) {
        self.id = id
        self.name = name
        self.storageDir = storageDir
    }

    enum CodingKeys: String, CodingKey {
        case id, name
        case storageDir = "storage_dir"
    }
}

public struct Space: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "spaces"

    public var id: SpaceID
    public var name: String
    /// SF Symbol name or emoji.
    public var icon: String?
    /// Owned by Theming.
    public var theme: JSONText?
    public var profileID: ProfileID
    public var sortKey: String
    /// Today tabs idle longer than this are archived; nil never archives.
    public var archiveAfterHours: Int?

    public init(id: SpaceID = SpaceID(), name: String, icon: String? = nil, theme: JSONText? = nil,
                profileID: ProfileID, sortKey: String, archiveAfterHours: Int? = 12) {
        self.id = id
        self.name = name
        self.icon = icon
        self.theme = theme
        self.profileID = profileID
        self.sortKey = sortKey
        self.archiveAfterHours = archiveAfterHours
    }

    enum CodingKeys: String, CodingKey {
        case id, name, icon, theme
        case profileID = "profile_id"
        case sortKey = "sort_key"
        case archiveAfterHours = "archive_after_hours"
    }
}

/// One row of a space's sidebar: a tab, a folder, a split view or a note.
public struct SidebarItem: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "sidebar_items"

    public enum Kind: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
        case tab, folder, split, note
    }

    public enum Section: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
        case pinned, today
    }

    public var id: SidebarItemID
    public var spaceID: SpaceID
    /// Containing folder (or split), nil at the top level of the section.
    public var parentID: SidebarItemID?
    public var kind: Kind
    public var section: Section
    /// Name the user gave it; shown instead of `title` when set.
    public var titleOverride: String?
    /// Where a pinned tab goes back to.
    public var pinnedURL: String?
    public var currentURL: String?
    public var title: String
    public var faviconURL: String?
    public var sortKey: String
    public var lastActiveAt: Date?
    public var createdAt: Date
    /// Kind-specific data (split layout, note text), owned by the feature.
    public var payload: JSONText?

    public init(id: SidebarItemID = SidebarItemID(), spaceID: SpaceID, parentID: SidebarItemID? = nil, kind: Kind,
                section: Section, titleOverride: String? = nil, pinnedURL: String? = nil, currentURL: String? = nil,
                title: String = "", faviconURL: String? = nil, sortKey: String, lastActiveAt: Date? = nil,
                createdAt: Date = Date(), payload: JSONText? = nil) {
        self.id = id
        self.spaceID = spaceID
        self.parentID = parentID
        self.kind = kind
        self.section = section
        self.titleOverride = titleOverride
        self.pinnedURL = pinnedURL
        self.currentURL = currentURL
        self.title = title
        self.faviconURL = faviconURL
        self.sortKey = sortKey
        self.lastActiveAt = lastActiveAt
        self.createdAt = createdAt
        self.payload = payload
    }

    /// What the sidebar shows.
    public var displayTitle: String {
        if let titleOverride, !titleOverride.isEmpty { return titleOverride }
        if !title.isEmpty { return title }
        return currentURL ?? pinnedURL ?? ""
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, section, title, payload
        case spaceID = "space_id"
        case parentID = "parent_id"
        case titleOverride = "title_override"
        case pinnedURL = "pinned_url"
        case currentURL = "current_url"
        case faviconURL = "favicon_url"
        case sortKey = "sort_key"
        case lastActiveAt = "last_active_at"
        case createdAt = "created_at"
    }
}

/// Favorites (Essentials) are shared across spaces.
public struct Favorite: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "favorites"

    public var id: FavoriteID
    public var url: String
    public var title: String
    public var faviconURL: String?
    public var sortKey: String

    public init(id: FavoriteID = FavoriteID(), url: String, title: String, faviconURL: String? = nil, sortKey: String) {
        self.id = id
        self.url = url
        self.title = title
        self.faviconURL = faviconURL
        self.sortKey = sortKey
    }

    enum CodingKeys: String, CodingKey {
        case id, url, title
        case faviconURL = "favicon_url"
        case sortKey = "sort_key"
    }
}

/// One URL in one profile's history: the latest title and visit, plus a count.
public struct HistoryEntry: Codable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "history"

    public var id: Int64?
    public var profileID: ProfileID
    public var url: String
    public var title: String
    public var visitedAt: Date
    public var visitCount: Int

    public init(id: Int64? = nil, profileID: ProfileID, url: String, title: String, visitedAt: Date, visitCount: Int = 1) {
        self.id = id
        self.profileID = profileID
        self.url = url
        self.title = title
        self.visitedAt = visitedAt
        self.visitCount = visitCount
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    enum CodingKeys: String, CodingKey {
        case id, url, title
        case profileID = "profile_id"
        case visitedAt = "visited_at"
        case visitCount = "visit_count"
    }
}

/// A tab that left the sidebar (auto-archived, closed, or archived by hand).
public struct ArchiveEntry: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "archive"

    public enum Reason: String, Codable, Sendable, DatabaseValueConvertible {
        /// Idle longer than the space's archive_after_hours.
        case auto
        /// Closed by the user.
        case closed
        /// Archived explicitly.
        case manual
    }

    public var id: ArchiveEntryID
    public var spaceID: SpaceID
    public var url: String
    public var title: String
    public var faviconURL: String?
    public var archivedAt: Date
    public var reason: Reason

    public init(id: ArchiveEntryID = ArchiveEntryID(), spaceID: SpaceID, url: String, title: String,
                faviconURL: String? = nil, archivedAt: Date, reason: Reason) {
        self.id = id
        self.spaceID = spaceID
        self.url = url
        self.title = title
        self.faviconURL = faviconURL
        self.archivedAt = archivedAt
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey {
        case id, url, title, reason
        case spaceID = "space_id"
        case faviconURL = "favicon_url"
        case archivedAt = "archived_at"
    }
}

/// A routing rule; the Routing feature owns the payload's meaning.
public struct RoutingRule: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "routing_rules"

    public var id: RoutingRuleID
    public var sortKey: String
    public var payload: JSONText

    public init(id: RoutingRuleID = RoutingRuleID(), sortKey: String, payload: JSONText) {
        self.id = id
        self.sortKey = sortKey
        self.payload = payload
    }

    enum CodingKeys: String, CodingKey {
        case id, payload
        case sortKey = "sort_key"
    }
}

/// The browser window's restorable state (one row).
public struct WindowState: Codable, Hashable, Sendable {
    public var frame: Rect?
    public var sidebarWidth: Double
    public var activeSpaceID: SpaceID?
    /// Selected item in each space.
    public var activeItemBySpace: [SpaceID: SidebarItemID]

    public struct Rect: Codable, Hashable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    public init(frame: Rect? = nil, sidebarWidth: Double = 240, activeSpaceID: SpaceID? = nil,
                activeItemBySpace: [SpaceID: SidebarItemID] = [:]) {
        self.frame = frame
        self.sidebarWidth = sidebarWidth
        self.activeSpaceID = activeSpaceID
        self.activeItemBySpace = activeItemBySpace
    }
}

/// History search hit.
public struct HistoryMatch: Hashable, Sendable {
    public var entry: HistoryEntry
    /// Higher is better.
    public var score: Double
}
