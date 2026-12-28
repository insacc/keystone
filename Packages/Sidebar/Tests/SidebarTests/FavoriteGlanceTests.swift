import AppKit
import AppShell
import BrowserCore
import EngineKit
@testable import Sidebar
import SwiftUI
import Testing

@MainActor
@Test func unreadFollowsThePageTitle() async throws {
    let harness = try await GlanceHarness()
    let favorite = try await harness.addFavorite("https://mail.test/")
    #expect(harness.glance.unread(for: favorite) == nil)
    let tab = try await harness.load(favorite, pageTitle: "(3) Test")
    #expect(harness.glance.unread(for: favorite) == 3)
    for (title, count) in [("(120) Test", 120), ("(0) Test", nil), ("(2) Test", 2), ("Test", nil)] as [(String, Int?)] {
        tab.finishLoading(title: title)
        await harness.waitFor { harness.glance.unread(for: favorite) == count }
        #expect(harness.glance.unread(for: favorite) == count, "\(title)")
    }
    tab.finishLoading(title: "(5) Test")
    await harness.waitFor { harness.glance.unread(for: favorite) == 5 }
    tab.simulateCrash()
    await harness.waitFor { harness.glance.unread(for: favorite) == nil }
    #expect(harness.glance.unread(for: favorite) == nil, "a crashed page counts as not loaded")
    harness.finish()
}

@MainActor
@Test func closingThePageRemovesTheBadge() async throws {
    let harness = try await GlanceHarness()
    let favorite = try await harness.addFavorite("https://mail.test/")
    _ = try await harness.load(favorite, pageTitle: "(3) Test")
    #expect(harness.glance.unread(for: favorite) == 3)
    await harness.tabs.close(try #require(harness.tabs.favoriteSessionID(for: favorite.id)))
    #expect(harness.glance.unread(for: favorite) == nil)
    harness.finish()
}

@MainActor
@Test func turnedOffItemsStayOffAfterARelaunch() async throws {
    // On disk, opened again: the relaunched app has nothing in memory.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ks-glance-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("browser.sqlite")
    let harness = try await GlanceHarness(store: try BrowserStore.open(at: file))
    let favorite = try await harness.addFavorite(GlanceHarness.calendarURL)
    let events = try GlanceHarness.events(startingIn: 30)
    _ = try await harness.load(favorite, pageTitle: "(3) Test", events: events)
    await harness.glance.refreshMeetings(for: favorite)
    #expect(harness.glance.unread(for: favorite) == 3)
    #expect(harness.glance.showsMeetingRow(for: favorite, now: .now))
    #expect(harness.grid.meetingCaption(favorite, now: .now) != nil)

    await harness.glance.setUnreadShown(false, for: favorite)
    await harness.glance.setMeetingShown(false, for: favorite)
    #expect(harness.glance.unread(for: favorite) == nil)
    #expect(!harness.glance.showsMeetingRow(for: favorite, now: .now))
    #expect(harness.grid.meetingCaption(favorite, now: .now) == nil)
    harness.finish()

    let store = try BrowserStore.open(at: file)
    let relaunched = try await GlanceHarness(store: store)
    await relaunched.waitFor { !relaunched.glance.isUnreadShown(for: favorite) }
    #expect(!relaunched.glance.isUnreadShown(for: favorite))
    #expect(!relaunched.glance.isMeetingShown(for: favorite))
    await relaunched.glance.setUnreadShown(true, for: favorite)
    #expect(try await store.setting(SharedFavoriteGlanceSettings.key, as: FavoriteGlanceSettings.self)
        == FavoriteGlanceSettings(meetingHidden: [favorite.id.rawValue]))
    relaunched.finish()
}

/// Turning an item off in one window shows in the others, and none of them undoes it.
@MainActor
@Test func windowsShareWhatWasTurnedOff() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ks-glance-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("browser.sqlite")
    let harness = try await GlanceHarness(store: try BrowserStore.open(at: file))
    let session = await harness.tabs.makeSession(showing: harness.tabs.activeSpaceID)
    let second = SidebarContainerView(shell: harness.shell, session: session)
    let mail = try await harness.addFavorite("https://mail.test/")
    let chat = try await harness.addFavorite("https://chat.test/")
    let calendar = try await harness.addFavorite(GlanceHarness.calendarURL)
    _ = try await harness.load(mail, pageTitle: "(3) Test")
    #expect(second.glance.unread(for: mail) == 3)

    await harness.glance.setUnreadShown(false, for: mail)
    #expect(second.glance.unread(for: mail) == nil, "the other window's badge goes too")
    #expect(!second.glance.isUnreadShown(for: mail), "and its menu item is unchecked")
    // Both windows at once: neither change is lost.
    let (here, there) = (harness.glance, second.glance)
    async let chatOff: Void = there.setUnreadShown(false, for: chat)
    async let calendarOff: Void = here.setMeetingShown(false, for: calendar)
    _ = await (chatOff, calendarOff)
    let expected = FavoriteGlanceSettings(unreadHidden: [mail.id.rawValue, chat.id.rawValue],
                                          meetingHidden: [calendar.id.rawValue])
    #expect(harness.glance.settings == expected)
    #expect(second.glance.settings == expected)
    second.glance.stop()
    second.favorites.stop()
    harness.finish()

    let relaunched = try await GlanceHarness(store: try BrowserStore.open(at: file))
    await relaunched.waitFor { relaunched.glance.settings == expected }
    #expect(relaunched.glance.settings == expected)
    // Turned back on in one window, it is back in one opened later.
    await relaunched.glance.setUnreadShown(true, for: mail)
    let later = SidebarContainerView(shell: relaunched.shell)
    #expect(later.glance.isUnreadShown(for: mail))
    #expect(!later.glance.isUnreadShown(for: chat))
    later.glance.stop()
    later.favorites.stop()
    relaunched.finish()
}

@MainActor
@Test func theMenuOffersTheTogglesThatApply() async throws {
    guard #available(macOS 14.4, *) else { return }
    let harness = try await GlanceHarness()
    let mail = try await harness.addFavorite("https://mail.test/")
    let calendar = try await harness.addFavorite(GlanceHarness.calendarURL)
    func state(_ title: String, _ favorite: Favorite) -> NSControl.StateValue? {
        let menu = NSHostingMenu(rootView: harness.grid.menu(for: favorite))
        menu.update()
        return menu.items.first { $0.title == title }?.state
    }
    #expect(state("Show Unread Badge", mail) == .on)
    #expect(state("Show Time to Next Meeting", mail) == nil)
    #expect(state("Show Unread Badge", calendar) == .on)
    #expect(state("Show Time to Next Meeting", calendar) == .on)
    await harness.glance.setUnreadShown(false, for: mail)
    #expect(state("Show Unread Badge", mail) == .off)
    harness.finish()
}

@MainActor
@Test func calendarsAreReadWhenTheyFinishLoading() async throws {
    let harness = try await GlanceHarness()
    let favorite = try await harness.addFavorite(GlanceHarness.calendarURL)
    let tab = try await harness.load(favorite, events: try GlanceHarness.events(startingIn: 90, title: "Far"))
    await harness.waitFor { harness.glance.knownMeetings(for: favorite) != nil }

    tab.completesLoadsImmediately = false
    tab.reload()
    let session = try #require(harness.tabs.favoriteSessionID(for: favorite.id))
    await harness.waitFor { harness.tabs.tabStates[session]?.isLoading == true }
    try await Task.sleep(for: .milliseconds(50))
    let events = try GlanceHarness.events(startingIn: 30, title: "Near")
    tab.javaScriptHandler = { $0 == CalendarMeetings.readScript ? events : nil }
    tab.finishLoading()
    await harness.waitFor { harness.glance.nextMeeting(for: favorite, now: .now)?.title == "Near" }
    #expect(harness.glance.nextMeeting(for: favorite, now: .now)?.title == "Near")
    #expect(tab.executedScripts.allSatisfy { !$0.userGesture })

    // The caption outlives the page, and an error keeps what is known.
    tab.javaScriptHandler = { _ in throw EngineError.javaScript("gone") }
    await harness.glance.refreshMeetings(for: favorite)
    await harness.tabs.close(session)
    #expect(harness.grid.meetingCaption(favorite, now: .now) != nil)
    #expect(harness.glance.showsMeetingRow(for: favorite, now: .now))

    try await harness.tabs.store.removeFavorite(favorite.id)
    await harness.waitFor { harness.glance.meetings.isEmpty }
    #expect(harness.glance.meetings.isEmpty, "a removed favorite is forgotten")
    harness.finish()
}

@MainActor
@Test func aMissingJoinLinkIsLookedUpOnTheEventPage() async throws {
    let harness = try await GlanceHarness()
    let favorite = try await harness.addFavorite(GlanceHarness.calendarURL)
    let events = try GlanceHarness.events(startingIn: 30)
    let tab = try await harness.load(favorite, events: events)
    await harness.glance.refreshMeetings(for: favorite)
    #expect(harness.glance.nextMeeting(for: favorite, now: .now) != nil)
    #expect(harness.glance.nextMeeting(for: favorite, now: .now)?.joinURL == nil)

    tab.javaScriptHandler = { $0 == CalendarMeetings.readScript ? events : "<a href=\"https://zoom.us/j/12345\">" }
    await harness.glance.refreshMeetings(for: favorite)
    #expect(harness.glance.nextMeeting(for: favorite, now: .now)?.joinURL?.absoluteString == "https://zoom.us/j/12345")

    // Signed out: the page is on another site, so nothing is read from it.
    let reads = tab.executedScripts.count
    tab.load(try #require(URL(string: "https://accounts.google.com/")))
    let session = try #require(harness.tabs.favoriteSessionID(for: favorite.id))
    await harness.waitFor { harness.tabs.tabStates[session]?.url?.host() == "accounts.google.com" }
    await harness.glance.refreshMeetings(for: favorite)
    #expect(tab.executedScripts.count == reads)
    harness.finish()
}

@MainActor
@Test func aPictureThatFailsFallsBackToTheLastOne() async throws {
    let harness = try await GlanceHarness()
    let favorite = try await harness.addFavorite("https://a.test/")
    #expect(await harness.glance.snapshot(for: favorite) == nil)
    let tab = try await harness.load(favorite)
    tab.fakeView.frame = NSRect(x: 0, y: 0, width: 80, height: 60)
    let image = try #require(await harness.glance.snapshot(for: favorite))
    tab.fakeView.frame = .zero
    #expect(await harness.glance.snapshot(for: favorite) === image)

    let started = ContinuousClock.now
    let late = await FavoriteGlanceModel.image(within: .milliseconds(100)) {
        try? await Task.sleep(for: .seconds(20))
        return image
    }
    #expect(late == nil)
    #expect(ContinuousClock.now - started < .seconds(10), "a capture that hangs is given up")
    harness.finish()
}

@MainActor
@Test func tilesReadTheirUnreadCountToVoiceOver() async throws {
    let harness = try await GlanceHarness()
    let favorite = try await harness.addFavorite("https://mail.test/", title: "Mail")
    func tile(_ unread: Int?) -> FavoriteTile {
        FavoriteTile(favorite: favorite, state: .loaded, liveIcon: nil, audio: .silent, onSpeaker: {}, unread: unread)
    }
    #expect(tile(3).accessibilityTitle == "Mail, 3 unread")
    #expect(tile(nil).accessibilityTitle == "Mail")
    harness.finish()
}
