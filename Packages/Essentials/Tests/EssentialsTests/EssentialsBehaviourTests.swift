import AppShell
import BrowserCore
import EngineKit
@testable import Essentials
import Foundation
import Testing

// MARK: Downloads

@MainActor
@Test func downloadsGoToTheFolderWithUniqueNamesAndAreQuarantined() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let harness = try await Harness()
    let downloads = harness.essentials.downloads
    downloads.folder = directory
    try Data("old".utf8).write(to: directory.appendingPathComponent("report.pdf"))
    let (_, tab) = try await harness.open("https://a.example/")

    let download = tab.simulateDownload(url: URL(string: "https://a.example/report.pdf")!, suggestedFileName: "report.pdf",
                                        totalBytes: 1000)
    #expect(download.destination == directory.appendingPathComponent("report (1).pdf"))
    let record = try #require(downloads.records.first)
    #expect(record.fileName == "report (1).pdf")
    #expect(record.pageURL?.host() == "a.example")

    download.simulateProgress(250)
    #expect(record.fraction == 0.25)
    #expect(downloads.overallFraction == 0.25)
    #expect(DownloadsModel.describe(record).contains("of"))

    // The engine writes the file; on completion it gets the quarantine attribute.
    try Data(count: 1000).write(to: directory.appendingPathComponent("report (1).pdf"))
    download.simulateProgress(1000)
    #expect(record.status == .complete)
    #expect(downloads.active.isEmpty)
    #expect(hasQuarantine(directory.appendingPathComponent("report (1).pdf")))
    harness.tabs.stop()
}

@MainActor
@Test func downloadsCancelAndRetry() async throws {
    let harness = try await Harness()
    let downloads = harness.essentials.downloads
    downloads.folder = FileManager.default.temporaryDirectory
    let (_, tab) = try await harness.open("https://a.example/")
    let download = tab.simulateDownload(url: URL(string: "https://a.example/big.zip")!, suggestedFileName: "big.zip")
    let record = try #require(downloads.records.first)
    downloads.cancel(record)
    #expect(download.status == .canceled)
    #expect(record.status == .canceled)

    var restarted: URL?
    downloads.restart = { restarted = $0 }
    downloads.retry(record)
    #expect(restarted?.lastPathComponent == "big.zip")
    #expect(downloads.records.isEmpty)
    harness.tabs.stop()
}

@Test func downloadNamesAreSanitized() {
    #expect(DownloadsModel.sanitized("a/b:c.txt") == "a_b_c.txt")
    #expect(DownloadsModel.sanitized("..") == "download")
    #expect(DownloadsModel.sanitized(" .hidden") == "hidden")
}

// MARK: Permissions

@MainActor
@Test func permissionsAreRememberedPerSiteAndProfile() async throws {
    let harness = try await Harness()
    let permissions = harness.essentials.permissions
    var asked: [PermissionRequest] = []
    permissions.ask = { request in
        asked.append(request)
        return .init(decision: .allow, remember: true)
    }
    let (_, tab) = try await harness.open("https://meet.example/")
    let first = await tab.simulatePermissionRequest(origin: "https://meet.example", kinds: [.camera, .microphone])
    #expect(first == .allow)
    #expect(asked.count == 1)
    #expect(tab.profile.permissions.decision(for: "https://meet.example", kind: .camera) == .allow)

    // After a relaunch the engine's in-memory store is empty; the saved decision answers.
    let relaunched = PermissionsController(store: harness.store, overlays: nil)
    relaunched.ask = { _ in Issue.record("should not ask again"); return nil }
    let engine = FakeEngine()
    let site = URL(string: "https://meet.example/")
    let tab2 = engine.makeProfile(id: tab.profile.id, storageURL: URL(fileURLWithPath: "/tmp/p1"))
        .makeTab(url: site, options: TabOptions())
    #expect(await relaunched.decide(tab2, PermissionRequest(origin: "https://meet.example", kinds: [.camera])) == .allow)

    // Another profile is asked again.
    let other = engine.makeProfile(id: "other", storageURL: URL(fileURLWithPath: "/tmp/p2"))
        .makeTab(url: site, options: TabOptions())
    relaunched.ask = { _ in .init(decision: .deny, remember: false) }
    #expect(await relaunched.decide(other, PermissionRequest(origin: "https://meet.example", kinds: [.camera])) == .deny)
    #expect(relaunched.remembered(profile: "other", origin: "https://meet.example", kind: .camera) == nil)

    // Dismissing the prompt denies without remembering; forgetting removes a decision.
    relaunched.ask = { _ in nil }
    #expect(await relaunched.decide(other, PermissionRequest(origin: "https://x.example", kinds: [.geolocation])) == .deny)
    let entry = try #require(relaunched.remembered.first { $0.kind == .camera })
    await relaunched.forget(entry)
    #expect(relaunched.remembered(profile: tab.profile.id, origin: "https://meet.example", kind: .camera) == nil)
    harness.tabs.stop()
}

@MainActor
@Test func changesMadeInTheEngineStoreAreSaved() async throws {
    let harness = try await Harness()
    let (_, tab) = try await harness.open("https://cam.example/")
    let permissions = harness.essentials.permissions
    await permissions.attach(tab.profile)
    // Site controls (Protection) edit the engine's store directly.
    tab.profile.permissions.set(.deny, for: "https://cam.example", kind: .camera)
    #expect(permissions.remembered(profile: tab.profile.id, origin: "https://cam.example", kind: .camera) == .deny)
    for _ in 0..<50 {
        let saved = try await harness.store.setting(PermissionsController.settingKey,
                                                    as: [String: [String: PermissionDecision]].self)
        if saved?[tab.profile.id]?["https://cam.example|camera"] == .deny { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let saved = try await harness.store.setting(PermissionsController.settingKey,
                                                as: [String: [String: PermissionDecision]].self)
    #expect(saved?[tab.profile.id]?["https://cam.example|camera"] == .deny)

    // A fresh engine store (relaunch) gets the saved decisions back on attach.
    let relaunched = PermissionsController(store: harness.store, overlays: nil)
    let profile = FakeEngine().makeProfile(id: tab.profile.id, storageURL: URL(fileURLWithPath: "/tmp/p3"))
    await relaunched.attach(profile)
    #expect(profile.permissions.decision(for: "https://cam.example", kind: .camera) == .deny)
    profile.permissions.set(nil, for: "https://cam.example", kind: .camera)
    #expect(relaunched.remembered(profile: tab.profile.id, origin: "https://cam.example", kind: .camera) == nil)
    harness.tabs.stop()
}

// MARK: Tab switching

@MainActor
@Test func controlTabWalksRecentlyUsedTabs() async throws {
    let harness = try await Harness()
    var clock = Date(timeIntervalSince1970: 1_000)
    let switcher = harness.essentials.switcher
    switcher.now = { clock }
    let (first, _) = try await harness.open("https://a.example/")
    let (second, _) = try await harness.open("https://b.example/")
    let (third, _) = try await harness.open("https://c.example/")
    for id in [first, second, third] { switcher.noteActivated(id) }
    #expect(switcher.recent == [third, second, first])

    await switcher.cycle(forward: true)
    #expect(harness.tabs.activeItemID == second)
    clock += 0.3
    await switcher.cycle(forward: true)
    #expect(harness.tabs.activeItemID == first, "a quick second press goes one further")

    clock += 5
    switcher.noteActivated(harness.tabs.activeItemID)
    await switcher.cycle(forward: true)
    #expect(harness.tabs.activeItemID == third, "after a pause, ⌃Tab toggles back to the previous tab")
    clock += 0.3
    await switcher.cycle(forward: false)
    #expect(harness.tabs.activeItemID == first)
    harness.tabs.stop()
}

@MainActor
@Test func numberShortcutsPickFavoritesThenPinnedTabs() async throws {
    let harness = try await Harness()
    let favorite = try await harness.store.addFavorite(url: "https://mail.example/", title: "Mail", faviconURL: nil)
    let (pinned, _) = try await harness.open("https://docs.example/")
    try await harness.store.pin(pinned)
    let (last, _) = try await harness.open("https://last.example/", activate: false)
    let (other, _) = try await harness.open("https://other.example/")
    for _ in 0..<50 where harness.tabs.item(last) == nil || harness.tabs.item(pinned)?.section != .pinned {
        try await Task.sleep(for: .milliseconds(10))
    }
    let switcher = harness.essentials.switcher
    #expect(await switcher.numberedTargets() == [.favorite(favorite), .item(pinned)])

    await switcher.select(number: 2)
    #expect(harness.tabs.activeItemID == pinned)
    await switcher.select(number: 1)
    #expect(harness.tabs.activeTab?.state.url?.host() == "mail.example", "favorite opens")
    let mail = harness.tabs.activeItemID
    #expect(mail == harness.tabs.favoriteSessionID(for: favorite.id))
    await harness.tabs.activate(other)
    await switcher.select(number: 1)
    #expect(harness.tabs.activeItemID == mail, "an open favorite is switched to, not reopened")
    await switcher.select(number: 7)
    #expect(harness.tabs.activeItemID == mail, "no 7th target: nothing happens")

    await harness.tabs.activate(other)
    await switcher.togglePin()
    for _ in 0..<50 where harness.tabs.item(other)?.section != .pinned {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(harness.tabs.item(other)?.section == .pinned)
    await switcher.togglePin()
    for _ in 0..<50 where harness.tabs.item(other)?.section != .today {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(harness.tabs.item(other)?.section == .today)

    await switcher.selectLast()
    let lastID = harness.tabs.contents.flattened.last { $0.kind == .tab }?.id
    #expect(harness.tabs.activeItemID == lastID)
    harness.tabs.stop()
}
