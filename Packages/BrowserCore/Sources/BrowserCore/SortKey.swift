/// Fractional-index sort keys: strings that sort by plain byte order and can
/// always be split, so moving an item rewrites only that item's key.
///
/// Keys use the digits `0-9A-Za-z` (ASCII order) and never end in `0`, which
/// guarantees a key strictly between any two distinct keys exists.
public enum SortKey {
    static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    static let base = digits.count

    /// A key that sorts after `lower` and before `upper` (`nil` = unbounded).
    /// Precondition: `lower < upper` when both are given.
    public static func between(_ lower: String?, _ upper: String?) -> String {
        let low = lower.map(indices) ?? []
        let high = upper.map(indices)
        if let high { precondition(compare(low, high), "SortKey.between: \(lower ?? "nil") !< \(upper ?? "nil")") }
        return String(midpoint(low, high).map { digits[$0] })
    }

    /// `count` increasing keys after `lower` (and before `upper`), for bulk inserts.
    public static func sequence(_ count: Int, after lower: String? = nil, before upper: String? = nil) -> [String] {
        var keys: [String] = []
        var previous = lower
        for _ in 0..<count {
            let key = between(previous, upper)
            keys.append(key)
            previous = key
        }
        return keys
    }

    private static func indices(_ key: String) -> [Int] {
        key.map { character in
            guard let index = digits.firstIndex(of: character) else {
                preconditionFailure("SortKey: invalid character \(character) in \(key)")
            }
            return index
        }
    }

    /// Lexicographic `a < b`.
    private static func compare(_ lhs: [Int], _ rhs: [Int]) -> Bool {
        lhs.lexicographicallyPrecedes(rhs)
    }

    private static func midpoint(_ low: [Int], _ high: [Int]?) -> [Int] {
        if let high {
            // Shared prefix (treating missing low digits as 0) is kept as-is.
            var shared = 0
            while shared < high.count, (shared < low.count ? low[shared] : 0) == high[shared] {
                shared += 1
            }
            if shared > 0 {
                let rest = midpoint(Array(low.dropFirst(shared)), Array(high.dropFirst(shared)))
                return Array(high.prefix(shared)) + rest
            }
        }
        let lowDigit = low.first ?? 0
        let highDigit = high?.first ?? base
        if highDigit - lowDigit > 1 {
            return [(lowDigit + highDigit) / 2]
        }
        if let high, high.count > 1 {
            return [high[0]]
        }
        return [lowDigit] + midpoint(Array(low.dropFirst()), nil)
    }
}
