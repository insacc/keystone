import AppKit
@testable import DesignSystem
import Network
import Testing

/// A 1x1 PNG.
private let iconBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
private let iconURL = "https://a.example/icon.png"

private func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("favicons-\(UUID().uuidString)")
}

private func files(in folder: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
}

/// Finished icon files, named by a SHA-256: an atomic write first makes a temporary file beside them.
private func icons(in folder: URL) -> [URL] {
    files(in: folder).filter { $0.lastPathComponent.count == 64 }
}

/// Waits for background work; false after `seconds` (at least: polls are 20 ms apart).
/// Real network round trips get a longer limit, as a loaded machine can take seconds per try.
@MainActor
private func eventually(seconds: Int = 5, _ condition: () -> Bool) async -> Bool {
    for _ in 0..<(seconds * 50) {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@MainActor
@Test func savedIconsAreThereAfterARelaunch() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let icon = try #require(Data(base64Encoded: iconBase64))
    let cache = FaviconCache()
    cache.keepIcons(in: folder)
    #expect(cache.store(icon, for: iconURL))
    #expect(!cache.store(Data("not an image".utf8), for: "https://b.example/icon.png"))
    #expect(await eventually { icons(in: folder).count == 1 })

    let relaunched = FaviconCache()
    relaunched.keepIcons(in: folder)
    #expect(relaunched.image(for: iconURL) != nil, "read from disk at once, without a download")
}

@MainActor
@Test func clearingRemovesIconsSavedInTheRange() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let icon = try #require(Data(base64Encoded: iconBase64))
    let cache = FaviconCache()
    cache.keepIcons(in: folder)
    cache.store(icon, for: iconURL)
    #expect(await eventually { icons(in: folder).count == 1 })
    let old = try #require(icons(in: folder).first)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: old.path)
    cache.store(icon, for: "https://b.example/icon.png")
    #expect(await eventually { icons(in: folder).count == 2 })

    cache.removeSavedIcons(since: Date().addingTimeInterval(-3600))
    #expect(await eventually { icons(in: folder).map(\.lastPathComponent) == [old.lastPathComponent] })
    cache.removeSavedIcons(since: nil)
    #expect(await eventually { icons(in: folder).isEmpty })
    #expect(cache.image(for: iconURL) != nil, "icons on screen stay until relaunch")
}

@MainActor
@Test func iconsNotWrittenForHalfAYearAreDropped() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let stale = folder.appendingPathComponent("stale")
    let recent = folder.appendingPathComponent("recent")
    for file in [stale, recent] { try Data("icon".utf8).write(to: file) }
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-181 * 86400)], ofItemAtPath: stale.path)
    FaviconCache().keepIcons(in: folder)
    #expect(await eventually { files(in: folder).map(\.lastPathComponent) == ["recent"] })
}

@MainActor
@Test func embeddedIconsLoadAndAreNotSaved() async {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let cache = FaviconCache()
    cache.keepIcons(in: folder)
    let embedded = "data:image/png;base64,\(iconBase64)"
    #expect(await eventually { cache.image(for: embedded) != nil })
    #expect(files(in: folder).isEmpty)
}

@Test func siteIconKeepsThePort() {
    #expect(FaviconCache.fallbackURL(forPage: "https://host.example:8443/x") == "https://host.example:8443/favicon.ico")
    #expect(FaviconCache.fallbackURL(forPage: "https://host.example/x") == "https://host.example/favicon.ico")
}

/// A free local port that refuses connections until an `IconServer` listens on it.
///
/// It is below the ephemeral range (49152 and up), which the kernel hands to every outgoing
/// connection on the machine, the cache's own included. An ephemeral port is free again once
/// this check closes it, so under load another socket could take it before the server
/// listens there.
private func closedPort() throws -> UInt16 {
    for _ in 0..<100 {
        let port = UInt16.random(in: 20000..<40000)
        if isFree(port) { return port }
    }
    throw POSIXError(.EADDRINUSE)
}

private func isFree(_ port: UInt16) -> Bool {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(descriptor) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = port.bigEndian
    return withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            bind(descriptor, generic, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        }
    }
}

/// Network tests wait this long: a real round trip on a loaded machine can take seconds,
/// and a hung request would still fail, since its timeout (30 s) is longer.
private let networkSeconds = 20

/// Answers every request on `port` with `body`. `stop()` returns once the listener and all
/// its connections are cancelled, so no network work is still running when the test
/// process exits after its last test.
private final class IconServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "FaviconCacheTests.IconServer")
    private let listener: NWListener
    // Touched on `queue` only.
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var requestedPaths: [String] = []
    private var listenerCancelled = false
    private var stopped: CheckedContinuation<Void, Never>?
    private var startResult: Result<Void, any Error>?
    private var started: CheckedContinuation<Void, any Error>?

    /// Starts serving and returns once the listener accepts connections. Throws if it cannot
    /// listen on `port`, for example because another socket took the port after `closedPort()`.
    static func start(serving body: Data, on port: UInt16) async throws -> IconServer {
        let server = try IconServer(serving: body, on: port)
        do {
            try await server.waitUntilListening()
        } catch {
            await server.stop()
            throw error
        }
        return server
    }

    private init(serving body: Data, on port: UInt16) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters, on: #require(NWEndpoint.Port(rawValue: port)))
        let head = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        listener.newConnectionHandler = { [self] connection in
            let key = ObjectIdentifier(connection)
            connections[key] = connection
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .failed: connection.cancel()
                case .cancelled:
                    connections[key] = nil
                    finishIfStopped()
                default: break
                }
            }
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] request, _, _, _ in
                // "GET /icon.png HTTP/1.1"
                let line = String(bytes: request ?? Data(), encoding: .utf8)?.split(separator: " ") ?? []
                if line.count > 1 { requestedPaths.append(String(line[1])) }
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.stateUpdateHandler = { [self] state in
            switch state {
            case .ready: finishStarting(.success(()))
            // A loopback listener that waits or fails cannot bind the port: say so instead of
            // letting the test time out.
            case .waiting(let error), .failed(let error): finishStarting(.failure(error))
            case .cancelled:
                finishStarting(.failure(CancellationError()))
                listenerCancelled = true
                finishIfStopped()
            default: break
            }
        }
        listener.start(queue: queue)
    }

    /// The path of every request so far.
    func paths() -> [String] { queue.sync { requestedPaths } }

    private func waitUntilListening() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                if let startResult {
                    continuation.resume(with: startResult)
                } else {
                    started = continuation
                }
            }
        }
    }

    /// On `queue`: records the first outcome of starting and resumes `waitUntilListening()`.
    private func finishStarting(_ result: Result<Void, any Error>) {
        guard startResult == nil else { return }
        startResult = result
        started?.resume(with: result)
        started = nil
    }

    /// Cancels the listener and every open connection, and waits until all of them are cancelled.
    func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                stopped = continuation
                listener.newConnectionHandler = nil
                for connection in connections.values { connection.cancel() }
                listener.cancel()
                finishIfStopped()
            }
        }
    }

    /// On `queue`: resumes `stop()` once nothing is left running.
    private func finishIfStopped() {
        guard listenerCancelled, connections.isEmpty, let continuation = stopped else { return }
        stopped = nil
        continuation.resume()
    }
}

@MainActor
@Test func refusedConnectionsAreRetried() async throws {
    let icon = try #require(Data(base64Encoded: iconBase64))
    let port = try closedPort()
    let url = "http://localhost:\(port)/b.png"
    let cache = FaviconCache(retryDelays: [1, 1, 1])
    #expect(cache.image(for: url) == nil)
    try await Task.sleep(for: .milliseconds(300))  // the first try is refused
    let server = try await IconServer.start(serving: icon, on: port)
    #expect(await eventually(seconds: networkSeconds) { cache.image(for: url) != nil })
    await server.stop()
}

@MainActor
@Test func unreachableIconsLoadWhenTheNetworkChanges() async throws {
    let icon = try #require(Data(base64Encoded: iconBase64))
    let port = try closedPort()
    let url = "http://localhost:\(port)/b.png"
    let cache = FaviconCache(retryDelays: [0.05])
    #expect(cache.image(for: url) == nil)
    #expect(await eventually(seconds: networkSeconds) { cache.unreachable.contains(url) }, "gives up instead of hanging")
    let server = try await IconServer.start(serving: icon, on: port)
    #expect(await eventually(seconds: networkSeconds) {
        cache.networkChanged()
        return cache.image(for: url) != nil
    })
    await server.stop()
}

/// A session can end while its site is out of reach: the retries still due must not be made.
@MainActor
@Test func aStoppedCacheMakesNoMoreRequests() async throws {
    let icon = try #require(Data(base64Encoded: iconBase64))
    let port = try closedPort()
    let site = "http://localhost:\(port)"
    let stopped = FaviconCache(retryDelays: [1, 1, 1])
    let running = FaviconCache(retryDelays: [1, 1, 1])
    #expect(stopped.image(for: "\(site)/stopped.png") == nil)
    #expect(running.image(for: "\(site)/running.png") == nil)
    try await Task.sleep(for: .milliseconds(300))  // both were refused and wait to try again
    stopped.stop()
    let server = try await IconServer.start(serving: icon, on: port)
    #expect(await eventually(seconds: networkSeconds) { running.image(for: "\(site)/running.png") != nil })
    #expect(stopped.image(for: "\(site)/new.png") == nil)
    stopped.networkChanged()
    try await Task.sleep(for: .milliseconds(1500))  // past the next retry too
    #expect(Set(server.paths()) == ["/running.png"])
    await server.stop()
}

/// The incognito cache holds icons like any other, but has no folder to put them in.
@MainActor
@Test func theInMemoryCacheWritesNoFiles() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let icon = try #require(Data(base64Encoded: iconBase64))
    let saved = FaviconCache()
    saved.keepIcons(in: folder)
    let memory = FaviconCache.inMemory()
    #expect(memory.store(icon, for: iconURL))
    #expect(memory.image(for: iconURL) != nil)
    #expect(saved.image(for: iconURL) == nil, "caches share nothing")
    #expect((memory.session.configuration.urlCache?.diskCapacity ?? 0) == 0, "downloads are not cached on disk")

    // The saved cache's file is there, so a file from the other one would have been too.
    saved.store(icon, for: "https://b.example/icon.png")
    #expect(await eventually { !icons(in: folder).isEmpty })
    #expect(icons(in: folder).count == 1)
}
