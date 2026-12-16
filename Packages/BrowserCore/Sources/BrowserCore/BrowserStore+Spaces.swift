import Foundation
import GRDB

// Profiles and spaces.
public extension BrowserStore {
    func profiles() async throws -> [Profile] {
        try await read { db in try Profile.order(Column("name")).fetchAll(db) }
    }

    /// Creates a profile with its own storage directory name.
    func createProfile(name: String) async throws -> Profile {
        let profile = Profile(name: name, storageDir: "Profile-\(UUID().uuidString.prefix(8))")
        try await write { db in try profile.insert(db) }
        return profile
    }

    func renameProfile(_ id: ProfileID, to name: String) async throws {
        try await write { db in
            guard var profile = try Profile.fetchOne(db, key: id) else { throw BrowserStoreError.notFound("\(id)") }
            profile.name = name
            try profile.update(db)
        }
    }

    /// Deletes a profile that no space uses any more.
    func deleteProfile(_ id: ProfileID) async throws {
        try await write { db in
            guard try Space.filter(Column("profile_id") == id).fetchCount(db) == 0 else {
                throw BrowserStoreError.invalidMove("profile \(id) still has spaces")
            }
            _ = try Profile.deleteOne(db, key: id)
        }
    }

    func observeProfiles() -> AsyncThrowingStream<[Profile], any Error> {
        observe { db in try Profile.order(Column("name")).fetchAll(db) }
    }

    func spaces() async throws -> [Space] {
        try await read(Self.fetchSpaces)
    }

    func space(_ id: SpaceID) async throws -> Space? {
        try await read { db in try Space.fetchOne(db, key: id) }
    }

    func observeSpaces() -> AsyncThrowingStream<[Space], any Error> {
        observe(Self.fetchSpaces)
    }

    /// Creates a space; `profileID` nil uses the first profile. It takes over the
    /// archive limit when every existing space has the same one.
    func createSpace(name: String, icon: String? = nil, profileID: ProfileID? = nil,
                     placement: Placement<SpaceID> = .bottom) async throws -> Space {
        try await write { db in
            let profile = try profileID ?? Profile.order(Column("name")).fetchOne(db)?.id
            guard let profile else { throw BrowserStoreError.notFound("profile") }
            let existing = try Self.fetchSpaces(db)
            let key = try Ordering.key(for: placement, in: existing.map { ($0.id, $0.sortKey) })
            var space = Space(name: name, icon: icon, profileID: profile, sortKey: key)
            // One limit everywhere reads as a global setting, so a new space follows it.
            if let first = existing.first,
               existing.allSatisfy({ $0.archiveAfterHours == first.archiveAfterHours }) {
                space.archiveAfterHours = first.archiveAfterHours
            }
            try space.insert(db)
            return space
        }
    }

    /// Changes a space's fields (not its id or order; use `moveSpace`).
    func updateSpace(_ id: SpaceID, _ change: @escaping @Sendable (inout Space) -> Void) async throws {
        try await write { db in
            guard var space = try Space.fetchOne(db, key: id) else { throw BrowserStoreError.notFound("\(id)") }
            let key = space.sortKey
            change(&space)
            space.id = id
            space.sortKey = key
            try space.update(db)
        }
    }

    func renameSpace(_ id: SpaceID, to name: String) async throws {
        try await updateSpace(id) { $0.name = name }
    }

    func moveSpace(_ id: SpaceID, to placement: Placement<SpaceID>) async throws {
        try await write { db in
            guard var space = try Space.fetchOne(db, key: id) else { throw BrowserStoreError.notFound("\(id)") }
            let siblings = try Self.fetchSpaces(db).filter { $0.id != id }.map { ($0.id, $0.sortKey) }
            space.sortKey = try Ordering.key(for: placement, in: siblings)
            try space.update(db)
        }
    }

    /// Deletes a space with its sidebar and archive. The last space cannot be deleted.
    func deleteSpace(_ id: SpaceID) async throws {
        try await write { db in
            guard try Space.fetchCount(db) > 1 else { throw BrowserStoreError.lastSpace }
            _ = try Space.deleteOne(db, key: id)
        }
    }

    nonisolated internal static func fetchSpaces(_ db: Database) throws -> [Space] {
        try Space.order(Column("sort_key")).fetchAll(db)
    }
}
