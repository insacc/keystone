import Foundation

/// A capability a page can ask for.
public enum PermissionKind: String, Sendable, Hashable, CaseIterable, Codable {
    case camera
    case microphone
    case screenCapture
    case geolocation
    case notifications
    case clipboard
    case midi
    case storageAccess
    case windowManagement
    case localFonts
    case idleDetection
    case protectedMedia
    case other
}

public enum PermissionDecision: String, Sendable, Hashable, Codable {
    case allow
    case deny
}

/// Per-profile permission memory: origin + kind → decision.
///
/// In memory only; BrowserCore persists it (observe `onChange`). The engine
/// consults it before asking `EngineTabDelegate.tab(_:permissionRequest:)`.
@MainActor
public final class PermissionStore {
    public struct Key: Hashable, Sendable, Codable {
        public var origin: String
        public var kind: PermissionKind
        public init(origin: String, kind: PermissionKind) {
            self.origin = origin
            self.kind = kind
        }
    }

    public private(set) var decisions: [Key: PermissionDecision] = [:]
    /// Called after every change with the key that changed (`nil` after `removeAll`).
    public var onChange: ((Key?) -> Void)?

    public init() {}

    public func decision(for origin: String, kind: PermissionKind) -> PermissionDecision? {
        decisions[Key(origin: origin, kind: kind)]
    }

    public func set(_ decision: PermissionDecision?, for origin: String, kind: PermissionKind) {
        let key = Key(origin: origin, kind: kind)
        decisions[key] = decision
        onChange?(key)
    }

    public func removeAll() {
        decisions.removeAll()
        onChange?(nil)
    }
}
