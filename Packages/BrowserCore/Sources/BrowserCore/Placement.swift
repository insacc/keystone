import GRDB

/// Where to put something among its siblings.
public enum Placement<ID: Hashable & Sendable>: Sendable, Equatable {
    case top
    case bottom
    case before(ID)
    case after(ID)
}

enum Ordering {
    /// The sort key for `placement` among `siblings` (already sorted by key).
    static func key<ID: Hashable>(for placement: Placement<ID>, in siblings: [(id: ID, key: String)]) throws -> String {
        switch placement {
        case .top:
            return SortKey.between(nil, siblings.first?.key)
        case .bottom:
            return SortKey.between(siblings.last?.key, nil)
        case .before(let anchor):
            guard let index = siblings.firstIndex(where: { $0.id == anchor }) else {
                throw BrowserStoreError.notFound("placement anchor \(anchor)")
            }
            return SortKey.between(index > 0 ? siblings[index - 1].key : nil, siblings[index].key)
        case .after(let anchor):
            guard let index = siblings.firstIndex(where: { $0.id == anchor }) else {
                throw BrowserStoreError.notFound("placement anchor \(anchor)")
            }
            return SortKey.between(siblings[index].key, index + 1 < siblings.count ? siblings[index + 1].key : nil)
        }
    }
}
