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

/// Waits for background work; false after five seconds.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<250 {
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

/// A local port that refuses connections until `serve` is called.
private func closedPort() throws -> UInt16 {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(descriptor) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let status = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            bind(descriptor, generic, length) == 0 ? getsockname(descriptor, generic, &length) : -1
        }
    }
    try #require(status == 0)
    return UInt16(bigEndian: address.sin_port)
}

/// Answers every request on `port` with `body` until cancelled.
private func serve(_ body: Data, on port: UInt16) throws -> NWListener {
    let parameters = NWParameters.tcp
    parameters.allowLocalEndpointReuse = true
    let listener = try NWListener(using: parameters, on: #require(NWEndpoint.Port(rawValue: port)))
    let head = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
    listener.newConnectionHandler = { connection in
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    listener.start(queue: .global())
    return listener
}

@MainActor
@Test func refusedConnectionsAreRetried() async throws {
    let icon = try #require(Data(base64Encoded: iconBase64))
    let port = try closedPort()
    let url = "http://localhost:\(port)/b.png"
    let cache = FaviconCache(retryDelays: [1, 1, 1])
    #expect(cache.image(for: url) == nil)
    try await Task.sleep(for: .milliseconds(300))  // the first try is refused
    let server = try serve(icon, on: port)
    defer { server.cancel() }
    #expect(await eventually { cache.image(for: url) != nil })
}

@MainActor
@Test func unreachableIconsLoadWhenTheNetworkChanges() async throws {
    let icon = try #require(Data(base64Encoded: iconBase64))
    let port = try closedPort()
    let url = "http://localhost:\(port)/b.png"
    let cache = FaviconCache(retryDelays: [0.05])
    #expect(cache.image(for: url) == nil)
    #expect(await eventually { cache.unreachable.contains(url) }, "gives up instead of hanging")
    let server = try serve(icon, on: port)
    defer { server.cancel() }
    #expect(await eventually {
        cache.networkChanged()
        return cache.image(for: url) != nil
    })
}
