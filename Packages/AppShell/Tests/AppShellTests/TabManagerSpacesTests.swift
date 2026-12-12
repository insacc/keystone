@testable import AppShell
import BrowserCore
import EngineKit
import Foundation
import Testing

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
@Test func archivingAnItemClosesItsTabAndSelectsANeighbour() async throws {
    let store = try BrowserStore.inMemory()
    let tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-arch"))
    await tabs.start()
    let first = try #require(await tabs.openTab(URL(string: "https://a.example/")!))
    let second = try #require(await tabs.openTab(URL(string: "https://b.example/")!))
    await waitFor { tabs.contents.flattened.count == 2 }  // neighbours come from the observed contents
    await tabs.archive(second, reason: .manual)
    #expect(tabs.activeItemID == first)
    #expect(tabs.liveTab(for: second) == nil)
    #expect(try await store.item(second) == nil)
    let entry = try #require(try await store.archiveEntries().first)
    #expect(entry.reason == .manual)
    #expect(entry.url.contains("b.example"))
    tabs.stop()

    let providers = CommandBarProviderRegistry()
    providers.register(CommandBarProvider(id: "b", title: "B", order: 2) { [] })
    providers.register(CommandBarProvider(id: "a", title: "A", order: 1) { [] })
    providers.register(CommandBarProvider(id: "b", title: "B2", order: 0) { [] })
    #expect(providers.providers.map(\.title) == ["B2", "A"])
    providers.unregister("a")
    #expect(providers.providers.count == 1)
}

@MainActor
@Test func movingATabToAnotherProfileReloadsItThere() async throws {
    let store = try BrowserStore.inMemory()
    let engine = FakeEngine()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ks-spaces-\(UUID().uuidString)")
    let tabs = TabManager(store: store, engine: engine, engineStorageRoot: root)
    await tabs.start()
    let home = try #require(tabs.activeSpaceID)
    let sameProfile = try await store.createSpace(name: "Reading")
    let work = try await store.createProfile(name: "Work")
    let workSpace = try await store.createSpace(name: "Work", profileID: work.id)
    await waitFor { tabs.spaces.count == 3 && tabs.profileList.count == 2 }

    let first = try #require(await tabs.openTab(URL(string: "https://a.example/")!))
    let second = try #require(await tabs.openTab(URL(string: "https://b.example/")!))
    let tab = try #require(tabs.liveTab(for: second))
    #expect(!tabs.moveChangesProfile(second, to: sameProfile.id))
    #expect(tabs.moveChangesProfile(second, to: workSpace.id))

    // Same profile: the engine tab survives; the active space selects a neighbour.
    await tabs.moveToSpace(second, sameProfile.id)
    #expect(tabs.activeItemID == first)
    #expect(tabs.liveTab(for: second) === tab)
    #expect(try await store.item(second)?.spaceID == sameProfile.id)

    // Other profile: the tab is recreated in that profile when shown.
    await tabs.moveToSpace(first, workSpace.id)
    #expect(tabs.liveTab(for: first) == nil)
    #expect(tabs.activeItemID == nil)
    await tabs.activate(first)
    #expect(tabs.activeSpaceID == workSpace.id)
    #expect(tabs.liveTab(for: first)?.profile.storageURL == tabs.storageURL(of: work))
    #expect(tabs.adjacentSpace(-1) == sameProfile.id)
    #expect(tabs.adjacentSpace(1) == nil)

    // Deleting the active space archives its tabs into the fallback.
    try await tabs.deleteSpace(workSpace.id, archivingInto: home)
    #expect(tabs.activeSpaceID == home)
    #expect(try await store.item(first) == nil)
    #expect(try await store.archiveEntries(in: home).contains { $0.url.contains("a.example") })

    // The now-unused profile can go, with its data.
    try FileManager.default.createDirectory(at: tabs.storageURL(of: work), withIntermediateDirectories: true)
    try await tabs.deleteProfile(work.id)
    #expect(!FileManager.default.fileExists(atPath: tabs.storageURL(of: work).path))
    await waitFor { tabs.profileList.count == 1 }
    #expect(tabs.profileList.count == 1)
    tabs.stop()
    try? FileManager.default.removeItem(at: root)
}
