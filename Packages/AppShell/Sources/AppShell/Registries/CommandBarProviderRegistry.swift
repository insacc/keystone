import Foundation

/// One result a feature contributes to the command bar.
public struct CommandBarItem: Identifiable {
    /// Unique within its provider.
    public let id: String
    public var title: String
    public var subtitle: String
    /// SF Symbol name.
    public var icon: String
    /// Matched against the query along with the title, and shown for addresses.
    public var url: String?
    /// More recent items rank higher among equal matches.
    public var date: Date?
    public var action: @MainActor () -> Void

    public init(id: String, title: String, subtitle: String = "", icon: String, url: String? = nil, date: Date? = nil,
                action: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.url = url
        self.date = date
        self.action = action
    }
}

/// A source of command bar results, shown under its own heading (e.g. "Archived").
/// The command bar calls `load` when it opens and filters the items as you type.
public struct CommandBarProvider: Identifiable {
    public let id: String
    public var title: String
    /// Lower comes first among providers (they follow the built-in groups).
    public var order: Int
    /// At most this many rows are shown.
    public var limit: Int
    public var load: @MainActor () async -> [CommandBarItem]

    public init(id: String, title: String, order: Int = 100, limit: Int = 4,
                load: @escaping @MainActor () async -> [CommandBarItem]) {
        self.id = id
        self.title = title
        self.order = order
        self.limit = limit
        self.load = load
    }
}

@MainActor
public final class CommandBarProviderRegistry {
    public private(set) var providers: [CommandBarProvider] = []

    public init() {}

    public func register(_ provider: CommandBarProvider) {
        providers.removeAll { $0.id == provider.id }
        providers.append(provider)
        providers.sort { $0.order < $1.order }
    }

    public func unregister(_ id: String) {
        providers.removeAll { $0.id == id }
    }
}
