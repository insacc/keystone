import AppKit
import AppShell
import BrowserCore
import EngineKit
@testable import Sidebar
import Testing

/// A favorite has one page per profile. What one says never shows for another's.
@MainActor
@Test func switchingToAnotherProfileShowsThatProfilesPage() async throws {
    let harness = try await GlanceHarness()
    let glance = harness.glance
    let personal = try #require(harness.tabs.activeSpaceID)
    let work = try await harness.addSpaceWithProfile("Work")
    let favorite = try await harness.addFavorite(GlanceHarness.calendarURL)
    func nextTitle() -> String? { glance.nextMeeting(for: favorite, now: .now)?.title }

    let personalTab = try await harness.load(favorite, pageTitle: "(3) Calendar",
                                             events: try GlanceHarness.events(startingIn: 30, title: "Dentist"))
    await harness.waitFor { nextTitle() == "Dentist" }
    #expect(nextTitle() == "Dentist")
    personalTab.fakeView.frame = NSRect(x: 0, y: 0, width: 80, height: 60)
    let personalPicture = try #require(await glance.snapshot(for: favorite))

    // Never opened in Work: nothing of Personal's shows there.
    await harness.tabs.switchToSpace(work)
    #expect(nextTitle() == nil)
    #expect(harness.grid.meetingCaption(favorite, now: .now) == nil)
    #expect(!glance.showsMeetingRow(for: favorite, now: .now))
    #expect(glance.unread(for: favorite) == nil)
    #expect(await glance.snapshot(for: favorite) == nil)

    let workTab = try await harness.load(favorite, events: try GlanceHarness.events(startingIn: 20, title: "Review"))
    #expect(workTab !== personalTab)
    await harness.waitFor { nextTitle() == "Review" }
    #expect(nextTitle() == "Review")
    workTab.fakeView.frame = .zero
    #expect(await glance.snapshot(for: favorite) == nil, "a failed capture never falls back to the other profile's page")

    // Back to a page that has long finished loading: its own meetings at once, then read again.
    let moved = try GlanceHarness.events(startingIn: 40, title: "Dentist, moved")
    personalTab.javaScriptHandler = { $0 == CalendarMeetings.readScript ? moved : nil }
    let reads = personalTab.executedScripts.count
    await harness.tabs.switchToSpace(personal)
    #expect(nextTitle()?.hasPrefix("Dentist") == true)
    await harness.waitFor { personalTab.executedScripts.count > reads }
    #expect(personalTab.executedScripts.count > reads, "the page is read again without hovering")
    personalTab.fakeView.frame = .zero
    #expect(await glance.snapshot(for: favorite) === personalPicture)

    try await harness.tabs.store.removeFavorite(favorite.id)
    await harness.waitFor { glance.meetings.isEmpty }
    #expect(glance.meetings.isEmpty, "forgotten in every profile")
    #expect(glance.snapshots.isEmpty)
    harness.finish()
}

/// Right after a switch the window still lists the previous space's tabs.
@MainActor
@Test func aTabOfThePreviousSpaceIsNotReadForTheNewOne() async throws {
    let harness = try await GlanceHarness()
    let work = try await harness.addSpaceWithProfile("Work")
    let favorite = try await harness.addFavorite(GlanceHarness.calendarURL)
    // A Today tab on the site stands in for the favorite's own page.
    let url = try #require(URL(string: GlanceHarness.calendarURL))
    let item = try #require(await harness.tabs.openTab(url))
    let tab = try #require(harness.tabs.liveTab(for: item) as? FakeTab)
    let events = try GlanceHarness.events(startingIn: 30)
    tab.javaScriptHandler = { $0 == CalendarMeetings.readScript ? events : nil }
    await harness.waitFor { harness.actions.loadedTab(for: favorite) != nil }
    await harness.glance.refreshMeetings(for: favorite)
    #expect(harness.glance.nextMeeting(for: favorite, now: .now) != nil)

    let session = harness.tabs.currentSession
    await harness.waitFor { session.contents.flattened.contains { $0.id == item } }
    let switching = Task { await harness.tabs.switchToSpace(work) }
    while session.activeSpaceID != work { await Task.yield() }
    // The switch now waits for the new space's tabs.
    #expect(session.contents.flattened.contains { $0.id == item }, "the moment this test is about")
    #expect(!harness.glance.hasPage(favorite))
    await switching.value
    #expect(harness.glance.knownMeetings(for: favorite) == nil)
    #expect(!harness.glance.hasPage(favorite))
    harness.finish()
}

/// Two windows on spaces with different profiles: each shows its own pages, focused or not.
@MainActor
@Test func eachWindowReadsItsOwnProfilesPages() async throws {
    let harness = try await GlanceHarness()
    let first = harness.tabs.currentSession
    let work = try await harness.addSpaceWithProfile("Work")
    let second = await harness.tabs.makeSession(showing: work)
    let other = SidebarContainerView(shell: harness.shell, session: second)
    other.glance.emptyReadRetries = []
    let mail = try await harness.addFavorite("https://mail.test/")
    let calendar = try await harness.addFavorite(GlanceHarness.calendarURL)
    await harness.waitFor { other.favorites.favorites.count == 2 }
    func nextTitle(_ container: SidebarContainerView) -> String? {
        container.glance.nextMeeting(for: calendar, now: .now)?.title
    }

    _ = try await harness.load(mail, pageTitle: "(3) Mail")
    _ = try await harness.load(calendar, events: try GlanceHarness.events(startingIn: 30, title: "Dentist"))
    await harness.waitFor { nextTitle(harness.container) == "Dentist" }
    #expect(harness.glance.unread(for: mail) == 3)
    #expect(nextTitle(harness.container) == "Dentist")
    await other.glance.refreshMeetings(for: calendar)
    #expect(other.glance.unread(for: mail) == nil, "never opened in this window's profile")
    #expect(!other.glance.hasPage(mail))
    #expect(nextTitle(other) == nil)

    harness.tabs.makeCurrent(second)
    #expect(harness.glance.unread(for: mail) == 3, "focus moving away changes nothing")
    #expect(other.glance.unread(for: mail) == nil)
    _ = try await harness.load(mail, pageTitle: "(7) Mail")
    _ = try await harness.load(calendar, events: try GlanceHarness.events(startingIn: 20, title: "Review"))
    await harness.waitFor { nextTitle(other) == "Review" }
    for focused in [second, first] {
        harness.tabs.makeCurrent(focused)
        await harness.glance.refreshMeetings(for: calendar)
        await other.glance.refreshMeetings(for: calendar)
        #expect(harness.glance.unread(for: mail) == 3)
        #expect(other.glance.unread(for: mail) == 7)
        #expect(nextTitle(harness.container) == "Dentist")
        #expect(nextTitle(other) == "Review")
    }
    other.glance.stop()
    other.favorites.stop()
    harness.finish()
}

/// Overlays float over the focused window, so a sidebar in the background opens no card there.
@MainActor
@Test func onlyTheFocusedWindowsSidebarOpensACard() async throws {
    let harness = try await GlanceHarness()
    let first = harness.tabs.currentSession
    let second = await harness.tabs.makeSession(showing: first.activeSpaceID)
    let favorite = try await harness.addFavorite("https://a.test/")
    harness.preview.openDelay = .milliseconds(10)
    harness.tabs.makeCurrent(second)
    harness.preview.pointerEntered(favorite)
    try await Task.sleep(for: .milliseconds(200))
    #expect(harness.preview.shownFavorite == nil)
    harness.preview.pointerExited(favorite)

    harness.tabs.makeCurrent(first)
    harness.preview.pointerEntered(favorite)
    // Checked often: a menu or drag in a test running alongside closes every card.
    await harness.waitFor { harness.preview.shownFavorite != nil }
    #expect(harness.preview.shownFavorite?.id == favorite.id)
    harness.finish()
}
