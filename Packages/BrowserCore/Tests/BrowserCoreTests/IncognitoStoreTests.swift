@testable import BrowserCore
import Foundation
import Testing

@MainActor
@Test func onlyStoresWithoutAFileAreInMemory() throws {
    #expect(try BrowserStore.inMemory().isInMemory)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ks-store-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(try !BrowserStore.open(at: folder.appendingPathComponent("Keystone.sqlite")).isInMemory)
}

@MainActor
@Test func copyingSettingsTakesEverySettingAndNothingElse() async throws {
    let saved = try BrowserStore.inMemory()
    try await saved.setSetting("a", to: ["x": 1])
    try await saved.setSetting("b", to: "two")
    let space = try #require(try await saved.spaces().first)
    try await saved.createTab(in: space.id, url: "https://a.example/")
    let copy = try BrowserStore.inMemory()
    try await copy.setSetting("b", to: "old")

    try await copy.copySettings(from: saved)
    #expect(try await copy.setting("a", as: [String: Int].self) == ["x": 1])
    #expect(try await copy.setting("b", as: String.self) == "two")
    let copiedSpace = try #require(try await copy.spaces().first)
    #expect(try await copy.items(in: copiedSpace.id).isEmpty)

    // One way only: what the copy changes stays there.
    try await copy.setSetting("a", to: ["x": 2])
    #expect(try await saved.setting("a", as: [String: Int].self) == ["x": 1])
}

@MainActor
@Test func aDiscardedStoreTakesNoMoreWrites() async throws {
    let store = try BrowserStore.inMemory()
    store.flushInterval = .milliseconds(5)
    let space = try #require(try await store.spaces().first)
    let tab = try await store.createTab(in: space.id, url: "https://a.example/")
    store.updateTab(tab.id, title: "Before")
    #expect(store.pendingUpdateCount == 1)

    store.discard()
    #expect(store.pendingUpdateCount == 0)
    store.updateTab(tab.id, title: "After")
    store.markActive(tab.id)
    #expect(store.pendingUpdateCount == 0)
    await store.flush()
    await #expect(throws: (any Error).self) { try await store.setSetting("a", to: 1) }
    await #expect(throws: (any Error).self) { try await store.spaces() }
    store.discard()  // a second time does nothing
}

/// A flush that is writing when the store goes away fails, and must not schedule another one.
@MainActor
@Test func aFlushCutShortByDiscardDoesNotReschedule() async throws {
    let store = try BrowserStore.inMemory()
    store.flushInterval = .milliseconds(5)
    let space = try #require(try await store.spaces().first)
    let tab = try await store.createTab(in: space.id, url: "https://a.example/")
    store.updateTab(tab.id, title: "Late")
    let flush = Task { await store.flush() }
    await Task.yield()
    store.discard()
    await flush.value
    try await Task.sleep(for: .milliseconds(30))
    #expect(store.pendingUpdateCount == 0)
}
