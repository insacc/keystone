import Foundation

/// Decides, per network request, whether it may proceed. Implemented by the
/// Protection module (ad and tracker blocking).
///
/// **Threading:** `decide(_:)` is called on the engine's network (IO) thread,
/// never the main thread, possibly concurrently, for every request of every tab
/// (hundreds per page). It must be fast (microseconds: precompiled matchers,
/// no I/O, no locks held long) and thread-safe. It must not touch AppKit or
/// main-actor state; copy whatever it needs into immutable, Sendable data.
public protocol RequestFilter: Sendable {
    func decide(_ request: FilterRequest) -> FilterDecision
}

public struct FilterRequest: Sendable, Equatable {
    public var url: URL
    public var resourceType: ResourceType
    /// Origin that initiated the request (e.g. "https://news.example"), if known.
    public var initiator: String?
    /// The tab that made the request, if it came from a tab.
    public var tabID: TabID?

    public init(url: URL, resourceType: ResourceType, initiator: String?, tabID: TabID?) {
        self.url = url
        self.resourceType = resourceType
        self.initiator = initiator
        self.tabID = tabID
    }
}

public enum FilterDecision: Sendable, Equatable {
    case allow
    case block
}

public enum ResourceType: String, Sendable, Hashable, CaseIterable {
    case mainFrame, subFrame, stylesheet, script, image, font, object, media
    case worker, xhr, ping, favicon, prefetch, cspReport, other
}

/// Convenience filter from a closure (must itself be thread-safe).
public struct ClosureRequestFilter: RequestFilter {
    private let body: @Sendable (FilterRequest) -> FilterDecision
    public init(_ body: @escaping @Sendable (FilterRequest) -> FilterDecision) { self.body = body }
    public func decide(_ request: FilterRequest) -> FilterDecision { body(request) }
}
