import BrowserCore
import Foundation

/// Where a tab is dropped relative to the page (or an existing split).
public enum SplitEdge: String, Codable, Sendable {
    case left, right, bottom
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

    /// Pane lengths for a total (dividers excluded), keeping each at least `minimum` when possible.
    nonisolated static func lengths(_ ratios: [Double], total: CGFloat, minimum: CGFloat = minPaneLength) -> [CGFloat] {
        guard !ratios.isEmpty else { return [] }
        let floor = min(minimum, total / CGFloat(ratios.count))
        var lengths = ratios.map { max(CGFloat($0) * total, floor) }
        let excess = lengths.reduce(0, +) - total
        if excess > 0, let widest = lengths.indices.max(by: { lengths[$0] < lengths[$1] }) {
            lengths[widest] -= excess
        }
        return lengths
    }

    /// The orientation a first drop creates.
    nonisolated static func orientation(for edge: SplitEdge) -> Orientation {
        edge == .bottom ? .vertical : .horizontal
    }
}

/// Which drop zone a point is in, for a page of `size` (top-left origin).
enum DropZones {
    /// The share of the width / height each edge zone takes.
    static let share: CGFloat = 0.3

    nonisolated static func edge(at point: CGPoint, in size: CGSize) -> SplitEdge? {
        guard size.width > 0, size.height > 0, CGRect(origin: .zero, size: size).contains(point) else { return nil }
        if point.y > size.height * (1 - share) { return .bottom }
        if point.x < size.width * share { return .left }
        if point.x > size.width * (1 - share) { return .right }
        return nil
    }

    /// The highlighted rect for an edge (top-left origin).
    nonisolated static func rect(for edge: SplitEdge, in size: CGSize) -> CGRect {
        switch edge {
        case .left: CGRect(x: 0, y: 0, width: size.width / 2, height: size.height)
        case .right: CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height)
        case .bottom: CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2)
        }
    }
}
