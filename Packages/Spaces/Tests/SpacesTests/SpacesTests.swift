import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Spaces
import Testing

@MainActor
private struct Harness {
    let shell: Shell
    let spaces: SpacesComponents
    let root: URL
    var tabs: TabManager { shell.tabManager }
    var controller: SpacesController { spaces.controller }

    init() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ks-spaces-\(UUID().uuidString)")
        shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(), engineStorageRoot: root)
        spaces = SpacesComponents(shell: shell)
        spaces.install(in: shell.registry)
        await shell.tabManager.start()
        await spaces.controller.load()
    }

    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func finish() {
        tabs.stop()
        spaces.swipe?.uninstall()
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
@Test func installsSwitcherCommandsAndProfilesPane() async throws {
    let harness = try await Harness()
    let registry = harness.shell.registry
    #expect(registry.sidebarSections.sections(in: .bottomBar).contains { $0.id == "spaces.switcher" })
    #expect(registry.settingsPanes.sections.contains { $0.id == "profiles" && $0.tab == .profiles })
    for id in ["space.new", "space.edit", "space.delete", "space.next", "space.previous", "space.switch.1", "space.switch.9"] {
        #expect(registry.commands.command(id) != nil, "\(id)")
    }
    #expect(registry.commands.command("space.switch.2")?.shortcut == KeyboardShortcut("2", modifiers: [.control]))
    #expect(registry.commands.command("space.next")?.shortcut?.modifiers == [.command, .option])
    #expect(registry.shortcuts.conflicts.isEmpty)
    harness.finish()

    let plain = FeatureRegistry()
    plain.install(SpacesFeature())
    #expect(plain.installedFeatureIDs == [SpacesFeature.id])
}

@MainActor
@Test func openLibraryListsSpacesAndBlocksSwipes() async throws {
    let harness = try await Harness()
    let library = harness.shell.registry.library
    let swipe = try #require(harness.spaces.swipe)
    #expect(library.sections.map(\.id) == ["spaces"])
    #expect(swipe.acceptsSwipe)
    library.show("spaces")
    #expect(!swipe.acceptsSwipe)
    library.close()
    #expect(swipe.acceptsSwipe)
    harness.finish()
}

/// The acceptance setup: "Work" with a new profile, "Personal" with the default.
@MainActor
@Test func spacesWithTheirOwnProfilesAndSwitching() async throws {
    let harness = try await Harness()
    let controller = harness.controller
    let home = try #require(harness.tabs.activeSpace)
    let defaultProfile = home.profileID
    try await controller.update(home.id, with: SpaceDraft(name: "Personal", icon: "house", colorHex: "#22C55E",
                                                          profile: .existing(defaultProfile)))
    let work = try await controller.create(SpaceDraft(name: "Work", icon: "💼", colorHex: "#3B82F6",
                                                      profile: .new("Work"), theme: JSONText(rawValue: "{\"v\":1}")))
    #expect(try await harness.tabs.store.spaces().first { $0.id == work.id }?.theme?.rawValue == "{\"v\":1}",
            "the theme picker's value is saved with the space")
    #expect(controller.draft(for: try await harness.tabs.store.spaces().first { $0.id == work.id }).theme != nil)
    #expect(harness.tabs.activeSpaceID == work.id, "creating switches to it")
    await harness.waitFor { controller.profiles.count == 2 && controller.spaces.first?.name == "Personal" }
    #expect(work.profileID != defaultProfile)
    #expect(controller.color(of: work).hex == "#3B82F6")
    // A colour another feature writes (the importer) survives this controller's next save.
    try await harness.tabs.store.setSetting("spaces.colors", to: [home.id.rawValue: "#22C55E", "imported": "#FF8000"])
    try await controller.update(work.id, with: controller.draft(for: try #require(await harness.tabs.store.space(work.id))))
    #expect(try await harness.tabs.store.setting("spaces.colors", as: [String: String].self)?["imported"] == "#FF8000")
    #expect(controller.spaces.map(\.name) == ["Personal", "Work"])
    #expect(controller.spaces.first?.icon == "house")

    // Each space's tabs run in its own profile's storage.
    let workTab = try #require(await harness.tabs.openTab(URL(string: "https://mail.example/")!))
    let workProfile = try #require(controller.profiles.first { $0.id == work.profileID })
    #expect(harness.tabs.liveTab(for: workTab)?.profile.storageURL == harness.tabs.storageURL(of: workProfile))

    // Ctrl+1 / previous / next, and the space remembers its tab.
    await controller.switchTo(number: 1)
    #expect(harness.tabs.activeSpaceID == home.id)
    let personalTab = try #require(await harness.tabs.openTab(URL(string: "https://mail.example/")!))
    #expect(harness.tabs.liveTab(for: personalTab)?.profile !== harness.tabs.liveTab(for: workTab)?.profile)
    await controller.switchBy(1)
    #expect(harness.tabs.activeSpaceID == work.id)
    #expect(harness.tabs.activeItemID == workTab)
    await controller.switchBy(1)
    #expect(harness.tabs.activeSpaceID == work.id, "no wrap past the last space")
    #expect(harness.shell.registry.commands.perform("space.switch.1"))
    await harness.waitFor { harness.tabs.activeSpaceID == home.id }
    #expect(harness.tabs.activeItemID == personalTab)

    // Switch titles follow the names; Move Tab commands exist per space.
    await harness.waitFor { harness.shell.registry.commands.command("space.switch.2")?.title == "Switch to Work" }
    #expect(harness.shell.registry.commands.command("space.switch.2")?.title == "Switch to Work")
    #expect(harness.shell.registry.commands.command("space.moveTab.\(work.id.rawValue)") != nil)
    harness.finish()
}

@MainActor
@Test func movingTheActiveTabWarnsWhenTheProfileChanges() async throws {
    let harness = try await Harness()
    let controller = harness.controller
    let home = try #require(harness.tabs.activeSpace)
    let work = try await controller.create(SpaceDraft(name: "Work", profile: .new("Work")))
    let same = try await controller.create(SpaceDraft(name: "Reading", profile: .existing(home.profileID)))
    await controller.switchTo(home.id)
    var asked: [String] = []
    harness.spaces.confirm = { message, _, _ in
        asked.append(message)
        return false
    }
    let tab = try #require(await harness.tabs.openTab(URL(string: "https://a.example/")!))
    await harness.spaces.moveActiveTab(to: work)
    #expect(asked.count == 1, "warned")
    #expect(try await harness.shell.store.item(tab)?.spaceID == home.id, "declined: stays")

    await harness.spaces.moveActiveTab(to: same)
    #expect(asked.count == 1, "same profile: no warning")
    #expect(try await harness.shell.store.item(tab)?.spaceID == same.id)
    harness.finish()
}

@MainActor
@Test func deletingSpacesAndProfiles() async throws {
    let harness = try await Harness()
    let controller = harness.controller
    let home = try #require(harness.tabs.activeSpace)
    let work = try await controller.create(SpaceDraft(name: "Work", profile: .new("Work")))
    _ = try #require(await harness.tabs.openTab(URL(string: "https://work.example/")!))
    await harness.waitFor { controller.profiles.count == 2 }
    let workProfile = try #require(controller.profiles.first { $0.id == work.profileID })
    #expect(!controller.canDelete(workProfile.id), "in use")

    var confirmed = false
    harness.spaces.confirm = { _, _, _ in confirmed }
    harness.spaces.confirmDelete(work)
    try await Task.sleep(for: .milliseconds(50))
    #expect(controller.spaces.count == 2, "cancelled")

    confirmed = true
    harness.spaces.confirmDelete(work)
    await harness.waitFor { controller.spaces.count == 1 }
    #expect(harness.tabs.activeSpaceID == home.id)
    let archived = try await harness.shell.store.archiveEntries(in: home.id)
    #expect(archived.contains { $0.url.contains("work.example") }, "tabs archived")
    await #expect(throws: BrowserStoreError.self) { try await controller.delete(home.id) }

    // The profile is free now; deleting it clears its data.
    #expect(controller.canDelete(workProfile.id))
    let storage = harness.tabs.storageURL(of: workProfile)
    try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
    try await controller.renameProfile(workProfile.id, to: "Old Work")
    await harness.waitFor { controller.profiles.contains { $0.name == "Old Work" } }
    #expect(controller.profiles.contains { $0.name == "Old Work" })
    try await controller.deleteProfile(workProfile.id)
    #expect(!FileManager.default.fileExists(atPath: storage.path))
    #expect(!controller.canDelete(home.profileID), "the last profile stays")
    harness.finish()
}

@Test func swipeFollowsTheFingersAndSnaps() {
    // Free travel in the middle, damped at the ends.
    #expect(SpaceSwipe.offset(for: -80, hasPrevious: true, hasNext: true) == -80)
    #expect(SpaceSwipe.offset(for: 80, hasPrevious: false, hasNext: true) == 20)
    // Far enough, or a flick, commits; otherwise it snaps back.
    #expect(SpaceSwipe.outcome(travel: -100, velocity: 0, width: 250, hasPrevious: true, hasNext: true) == .move(1))
    #expect(SpaceSwipe.outcome(travel: 100, velocity: 0, width: 250, hasPrevious: true, hasNext: true) == .move(-1))
    #expect(SpaceSwipe.outcome(travel: -30, velocity: 0, width: 250, hasPrevious: true, hasNext: true) == .cancel)
    #expect(SpaceSwipe.outcome(travel: -30, velocity: -2000, width: 250, hasPrevious: true, hasNext: true) == .move(1))
    #expect(SpaceSwipe.outcome(travel: -200, velocity: 0, width: 250, hasPrevious: true, hasNext: false) == .cancel)
}

@Test func colorsParse() {
    #expect(SpaceColor.nsColor("#FF0000")?.redComponent == 1)
    #expect(SpaceColor.nsColor("nope") == nil)
    #expect(SpaceDraft(name: " ", profile: .existing(ProfileID("p"))).isValid == false)
    #expect(SpaceDraft(name: "Work", profile: .new("")).isValid == false)
    #expect(SpaceDraft(name: "Work", profile: .new("Work")).isValid)
}
