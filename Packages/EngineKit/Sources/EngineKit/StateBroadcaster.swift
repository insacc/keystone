/// Fans one value out to any number of `AsyncStream`s. Each new stream first
/// yields the current value, then every change. Used by engine implementations
/// for `EngineTab.stateUpdates()`.
@MainActor
public final class StateBroadcaster<Value: Sendable & Equatable> {
    public private(set) var value: Value
    private var continuations: [Int: AsyncStream<Value>.Continuation] = [:]
    private var nextID = 0
    private var finished = false

    public init(_ initial: Value) { value = initial }

    /// Replaces the value; yields only if it changed.
    public func update(_ change: (inout Value) -> Void) {
        var copy = value
        change(&copy)
        guard copy != value else { return }
        value = copy
        for continuation in continuations.values { continuation.yield(copy) }
    }

    public func stream() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(16))
        continuation.yield(value)
        if finished {
            continuation.finish()
            return stream
        }
        let id = nextID
        nextID += 1
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }

    public func finish() {
        finished = true
        for continuation in continuations.values { continuation.finish() }
        continuations.removeAll()
    }

    public var subscriberCount: Int { continuations.count }
}
