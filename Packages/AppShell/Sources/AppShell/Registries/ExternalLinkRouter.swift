import BrowserCore
import Foundation

/// A link opened from another app (Mail, Slack, Finder).
public struct ExternalLink: Sendable, Equatable {
    public var url: URL
    /// The app that opened it, when macOS says (from the Apple Event's sender).
    public var sourceBundleID: String?

    public init(url: URL, sourceBundleID: String? = nil) {
        self.url = url
        self.sourceBundleID = sourceBundleID
    }
}

/// Where an external link opens.
public enum ExternalLinkDestination: Sendable, Equatable {
    /// A small Quick Window.
    case quickWindow
    /// A new tab in the space on screen.
    case currentSpace
    /// A new tab in a given space (switching to it).
    case space(SpaceID)
}

/// Decides where links from other apps open.
///
/// Rules are asked in `order` (lowest first); the first non-nil answer wins.
/// Quick Window registers the user's default ("open external links in…") at a
/// high order; Air Traffic Control registers its rules below it. With no
/// answer the link opens in the current space.
@MainActor
public final class ExternalLinkRouter {
    public typealias Rule = @MainActor (ExternalLink) -> ExternalLinkDestination?

    private struct Entry {
        var id: String
        var order: Int
        var rule: Rule
    }

    private var rules: [Entry] = []
    /// Shows a link in a Quick Window; installed by the Quick Window feature.
    public var presentQuickWindow: (@MainActor (ExternalLink) -> Void)?

    public init() {}

    public func register(_ id: String, order: Int = 100, rule: @escaping Rule) {
        rules.removeAll { $0.id == id }
        rules.append(Entry(id: id, order: order, rule: rule))
        rules.sort { $0.order < $1.order }
    }

    public func unregister(_ id: String) {
        rules.removeAll { $0.id == id }
    }

    public var ruleIDs: [String] { rules.map(\.id) }

    public func destination(for link: ExternalLink) -> ExternalLinkDestination {
        for entry in rules {
            if let destination = entry.rule(link) {
                // Quick Window needs its presenter; without it, fall back to a tab.
                if destination == .quickWindow, presentQuickWindow == nil { continue }
                return destination
            }
        }
        return .currentSpace
    }
}
