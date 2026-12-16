import BrowserCore
import Foundation

/// Where a tab is dropped relative to the page (or an existing split).
public enum SplitEdge: String, Codable, Sendable {
    case left, right, top, bottom

    var opposite: SplitEdge {
        switch self {
        case .left: .right
        case .right: .left
        case .top: .bottom
        case .bottom: .top
        }
    }

    /// The new pane goes before the existing ones.
    var isLeading: Bool { self == .left || self == .top }
}

/// A split's layout, kept in its sidebar item's payload.
struct SplitLayout: Codable, Equatable, Sendable {
    enum Orientation: String, Codable, Sendable {
        /// Panes side by side.
        case horizontal
        /// Panes stacked.
        case vertical
    }

    static let maxPanes = 4
    static let minPaneLength: CGFloat = 280

    var orientation: Orientation = .horizontal
    /// Each pane's share of the length, in pane order (sums to 1).
    var ratios: [Double] = []

    nonisolated static func decode(_ payload: JSONText?) -> SplitLayout {
        guard let data = payload?.rawValue.data(using: .utf8),
              let layout = try? JSONDecoder().decode(SplitLayout.self, from: data) else { return SplitLayout() }
        return layout
    }

    nonisolated var payload: JSONText? { try? JSONText(self) }

    /// Ratios for `count` panes: the saved ones if they fit, else equal shares.
    nonisolated func ratios(for count: Int) -> [Double] {
        guard count > 0 else { return [] }
        if ratios.count == count, ratios.allSatisfy({ $0 > 0 }) {
            let total = ratios.reduce(0, +)
            return ratios.map { $0 / total }
        }
        return Array(repeating: 1 / Double(count), count: count)
    }

    /// Ratios from pane lengths.
    nonisolated static func ratios(from lengths: [CGFloat]) -> [Double] {
        let total = lengths.reduce(0, +)
        guard total > 0 else { return [] }
        return lengths.map { Double($0 / total) }
    }

    /// 280 pt, or an equal share when the page is too small for that.
    nonisolated static func minimumLength(total: CGFloat, count: Int, minimum: CGFloat = minPaneLength) -> CGFloat {
        count > 0 ? min(minimum, total / CGFloat(count)) : minimum
    }

    /// Pane lengths for a total (dividers excluded), keeping each at least `minimum` when possible.
    /// Panes above the minimum make room for the others, in proportion to what they can spare.
    nonisolated static func lengths(_ ratios: [Double], total: CGFloat, minimum: CGFloat = minPaneLength) -> [CGFloat] {
        guard !ratios.isEmpty else { return [] }
        let floor = minimumLength(total: total, count: ratios.count, minimum: minimum)
        let lengths = ratios.map { max(CGFloat($0) * total, floor) }
        let sum = lengths.reduce(0, +)
        let excess = sum - total
        let spare = sum - floor * CGFloat(lengths.count)
        guard excess > 0, spare > 0 else { return lengths }
        return lengths.map { $0 - ($0 - floor) * excess / spare }
    }

    /// The orientation a first drop creates.
    nonisolated static func orientation(for edge: SplitEdge) -> Orientation {
        switch edge {
        case .left, .right: .horizontal
        case .top, .bottom: .vertical
        }
    }
}

/// Which drop zone a point is in, for a page of `size` (top-left origin).
/// Every point of the page is in one, the middle included (Arc).
enum DropZones {
    /// Height share of the top and bottom zones when starting a new split.
    static let verticalShare: CGFloat = 0.25

    /// `axis` is the existing split's orientation; nil when starting a new split.
    nonisolated static func edge(at point: CGPoint, in size: CGSize,
                                 axis: SplitLayout.Orientation? = nil) -> SplitEdge? {
        guard size.width > 0, size.height > 0,
              CGRect(origin: .zero, size: size).contains(point) else { return nil }
        let sideways: SplitEdge = point.x < size.width / 2 ? .left : .right
        let stacked: SplitEdge = point.y < size.height / 2 ? .top : .bottom
        switch axis {
        case .horizontal: return sideways
        case .vertical: return stacked
        case nil:
            let band = size.height * verticalShare
            return point.y < band || point.y > size.height - band ? stacked : sideways
        }
    }

    /// The highlighted rect for an edge (top-left origin): the share the new pane gets.
    nonisolated static func rect(for edge: SplitEdge, in size: CGSize, share: CGFloat = 0.5) -> CGRect {
        let width = size.width * share
        let height = size.height * share
        return switch edge {
        case .left: CGRect(x: 0, y: 0, width: width, height: size.height)
        case .right: CGRect(x: size.width - width, y: 0, width: width, height: size.height)
        case .top: CGRect(x: 0, y: 0, width: size.width, height: height)
        case .bottom: CGRect(x: 0, y: size.height - height, width: size.width, height: height)
        }
    }
}
