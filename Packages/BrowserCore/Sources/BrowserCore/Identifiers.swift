import Foundation
import GRDB

/// A typed identifier stored as text. `Tag` only keeps IDs of different
/// entities from being mixed up (`SpaceID` is not a `SidebarItemID`).
public struct EntityID<Tag>: Hashable, Sendable, Codable, CustomStringConvertible, DatabaseValueConvertible {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    /// A new random identifier.
    public init() { rawValue = UUID().uuidString.lowercased() }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var databaseValue: DatabaseValue { rawValue.databaseValue }

    public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> Self? {
        String.fromDatabaseValue(dbValue).map(Self.init)
    }
}

public typealias ProfileID = EntityID<Profile>
public typealias SpaceID = EntityID<Space>
public typealias SidebarItemID = EntityID<SidebarItem>
public typealias FavoriteID = EntityID<Favorite>
public typealias ArchiveEntryID = EntityID<ArchiveEntry>
public typealias RoutingRuleID = EntityID<RoutingRule>

/// A JSON document kept as text (theme, kind-specific payloads, settings).
/// The module that owns a column decides what goes in it.
public struct JSONText: Hashable, Sendable, Codable, DatabaseValueConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    /// Encodes `value` as JSON (keys sorted, so equal values compare equal).
    public init<Value: Encodable>(_ value: Value) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        rawValue = String(bytes: try encoder.encode(value), encoding: .utf8) ?? "null"
    }

    public func decode<Value: Decodable>(_ type: Value.Type = Value.self) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(rawValue.utf8))
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var databaseValue: DatabaseValue { rawValue.databaseValue }

    public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> Self? {
        String.fromDatabaseValue(dbValue).map(Self.init(rawValue:))
    }
}
