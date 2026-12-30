import Foundation
import os

/// Assertions and waiting used by every IntegrationTest check.
extension IntegrationTest {
    func check(_ name: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            results.passes += 1
            log("integration: PASS \(name)")
        } catch {
            results.failures.append("\(name): \(error)")
            log("integration: FAIL \(name): \(error)")
        }
    }

    func waitFor(_ what: String, timeout: Duration = .seconds(10),
                 _ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure("timed out waiting for \(what)")
    }

    func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    func required<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure("missing value") }
        return value
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@MainActor
final class Flag {
    private(set) var value = false
    func set() { value = true }
}

/// Fail before the engine's 5 s fallback can turn a stalled quit into a successful exit.
enum QuitDeadline {
    static let probeArgument = "--test-quit-deadline"
    static let failedRunArgument = "--test-failed-run"
    private static let deadline = OSAllocatedUnfairLock<DispatchTime?>(initialState: nil)

    static func arm() {
        let limit = DispatchTime.now() + .seconds(4)
        deadline.withLock { $0 = limit }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: limit) {
            deadline.withLock { if $0 == limit { fail() } }
        }
    }

    // Keep failed runs protected through teardown: the engine fallback exits with status 0.
    static func disarmOnSuccess(exitCode: Int32) {
        guard exitCode == 0 else { return }
        let returned = DispatchTime.now()
        deadline.withLock { limit in
            // A busy queue may not have run the timeout yet.
            if let limit, returned >= limit { fail() }
            limit = nil
        }
    }

    private static func fail() -> Never {
        log("integration: FAIL quit stalled")
        _exit(1)
    }
}

final class Counter: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    func increment() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}
