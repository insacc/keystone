import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Routing
import Testing

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(RoutingFeature())
    #expect(registry.installedFeatureIDs == [RoutingFeature.id])
}

@Test func quickWindowRulesKeepTheirStoredName() throws {
    // Rules saved before the rename say "littleArc"; they must still load as Quick Window rules.
    let rule = RouteRule(match: .domain, pattern: "figma.com", space: SpaceID(), openIn: .quickWindow)
    let json = try #require(String(data: try JSONEncoder().encode(rule), encoding: .utf8))
    #expect(json.contains(#""openIn":"littleArc""#))
    let decoded = try JSONDecoder().decode(RouteRule.self, from: Data(json.utf8))
    #expect(decoded.openIn == .quickWindow)
}

@Test func rulesMatchByDomainSubstringAndRegex() {
    let space = SpaceID()
    let figma = RouteRule(match: .domain, pattern: "figma.com", space: space)
    #expect(figma.matches(URL(string: "https://www.figma.com/file/abc")!))
    #expect(figma.matches(URL(string: "https://Figma.com/")!))
    #expect(figma.matches(URL(string: "https://embed.figma.com/x")!))
    #expect(!figma.matches(URL(string: "https://notfigma.com/")!))
    #expect(!figma.matches(URL(string: "https://figma.com.evil.example/")!))
    // Patterns pasted as URLs still mean their domain.
    #expect(RouteRule(match: .domain, pattern: "https://www.notion.so/team", space: space)
        .matches(URL(string: "https://notion.so/page")!))

    let meeting = RouteRule(match: .urlContains, pattern: "/J/", space: space)
    #expect(meeting.matches(URL(string: "https://zoom.us/j/123")!), "case-insensitive")
    #expect(!meeting.matches(URL(string: "https://zoom.us/s/123")!))

    let jira = RouteRule(match: .regex, pattern: #"^https://[a-z]+\.atlassian\.net/browse/"#, space: space)
    #expect(jira.matches(URL(string: "https://acme.atlassian.net/browse/KS-1")!))
    #expect(!jira.matches(URL(string: "https://acme.atlassian.net/wiki")!))
    let broken = RouteRule(match: .regex, pattern: "([", space: space)
    #expect(!broken.isValid)
    #expect(!broken.matches(URL(string: "https://a.example/([")!))

    var disabled = figma
    disabled.enabled = false
    #expect(!disabled.matches(URL(string: "https://figma.com/")!))
    #expect(!RouteRule(match: .urlContains, pattern: "  ", space: space).matches(URL(string: "https://a.example")!))
}

@Test func theFirstMatchingRuleWins() {
    let work = SpaceID(), personal = SpaceID(), gone = SpaceID()
    let rules = [
        RouteRule(match: .domain, pattern: "docs.google.com", space: gone),  // its space was deleted
        RouteRule(match: .domain, pattern: "google.com", space: work),
        RouteRule(match: .urlContains, pattern: "google", space: personal),
    ]
    let spaces: Set = [work, personal]
    #expect(RuleMatcher.firstMatch(rules, for: URL(string: "https://docs.google.com/d/1")!, spaces: spaces)?.space == work)
    #expect(RuleMatcher.firstMatch(rules, for: URL(string: "https://google.example/")!, spaces: spaces)?.space == personal)
    #expect(RuleMatcher.firstMatch(Array(rules.reversed()), for: URL(string: "https://mail.google.com")!,
                                   spaces: spaces)?.space == personal)
    #expect(RuleMatcher.firstMatch(rules, for: URL(string: "https://figma.com")!, spaces: spaces) == nil)
}

/// Acceptance (model level): a figma.com rule sends links from Slack into Work.
@MainActor
@Test func rulesRouteExternalLinksAndPersistTheirOrder() async throws {
    let store = try BrowserStore.inMemory()
    let tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-route"))
    await tabs.start()
    let home = try #require(tabs.activeSpace)
    let work = try await store.createSpace(name: "Work", profileID: home.profileID, placement: .bottom)
    await waitFor { tabs.spaces.count == 2 }

    let router = ExternalLinkRouter()
    router.register("quick-window", order: 1000) { _ in .currentSpace }  // Phase 11's setting
    let controller = RoutingController(tabs: tabs)
    controller.install(router: router)
    #expect(router.ruleIDs == ["air-traffic-control", "quick-window"])

    let figma = try #require(await controller.add(RouteRule(match: .domain, pattern: "figma.com", space: work.id)))
    await controller.add(RouteRule(match: .urlContains, pattern: "figma", space: home.id, openIn: .quickWindow))
    await waitFor { controller.rules.count == 2 }
    let slackLink = ExternalLink(url: URL(string: "https://www.figma.com/file/xyz")!, sourceBundleID: "com.tinyspeck.slackmacgap")
    #expect(router.destination(for: slackLink) == .space(work.id))
    #expect(router.destination(for: ExternalLink(url: URL(string: "https://example.com")!)) == .currentSpace,
            "no match falls back to the Links setting")

    // Reorder: the "contains" rule first now sends figma links to a Quick Window.
    await controller.move(from: [1], to: 0)
    await waitFor { controller.rules.first?.id != figma }
    router.presentQuickWindow = { _ in }
    #expect(router.destination(for: slackLink) == .quickWindow)

    // Disable it: back to Work.
    var first = try #require(controller.rules.first)
    first.enabled = false
    await controller.update(first)
    await waitFor { controller.rules.first?.enabled == false }
    #expect(router.destination(for: slackLink) == .space(work.id))

    // "Always open <current site> in <space>".
    await tabs.openTab(URL(string: "https://linear.app/team/issue/1")!)
    let created = try #require(await controller.alwaysOpenCurrentSite(in: work.id))
    #expect(created.pattern == "linear.app")
    await waitFor { controller.rules.count == 3 }
    #expect(router.destination(for: ExternalLink(url: URL(string: "https://linear.app/x")!)) == .space(work.id))

    await controller.delete(figma)
    await waitFor { controller.rules.count == 2 }
    controller.stop()
    tabs.stop()
}

// The existing routing tests call the controller directly. The three editor acceptance
// criteria require exercising Add, Save and Cancel through the sheet's actual callbacks.
@MainActor
private func withRuleEditor(_ test: @MainActor (RoutingSettingsView, RouteRule) async throws -> Void) async throws {
    let store = try BrowserStore.inMemory()
    let tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-route"))
    await tabs.start()
    defer { tabs.stop() }
    let space = try #require(tabs.activeSpaceID)
    let controller = RoutingController(tabs: tabs)
    controller.install(router: ExternalLinkRouter())
    defer { controller.stop() }
    try await test(RoutingSettingsView(controller: controller), RouteRule(match: .domain, pattern: "", space: space))
}

@MainActor
@Test func confirmingAddStoresExactlyOneRule() async throws {
    try await withRuleEditor { view, draft in
        var dismissed = false
        let editor = view.editor(for: draft, isNew: true) { dismissed = true }
        #expect(editor.isNew)
        var saved = draft
        saved.pattern = "example.com"
        let persistence = try #require(editor.save(saved))
        #expect(dismissed)
        await persistence.value
        let rows = try await view.controller.store.routingRules()
        try #require(rows.count == 1)
        saved.id = rows[0].id
        #expect(RouteRule.decode(rows[0]) == saved)
    }
}

@MainActor
@Test func confirmingSaveUpdatesWithoutDuplicating() async throws {
    try await withRuleEditor { view, draft in
        var original = draft
        original.pattern = "example.com"
        original.id = try #require(await view.controller.add(original))
        var dismissed = false
        let editor = view.editor(for: original, isNew: false) { dismissed = true }
        #expect(!editor.isNew)
        var changed = original
        changed.pattern = "changed.example.com"
        let persistence = try #require(editor.save(changed))
        #expect(dismissed)
        await persistence.value
        let rows = try await view.controller.store.routingRules()
        try #require(rows.count == 1)
        #expect(RouteRule.decode(rows[0]) == changed)
    }
}

@MainActor
@Test func cancellingEditorDiscardsUnsavedChanges() async throws {
    try await withRuleEditor { view, draft in
        var original = draft
        original.pattern = "example.com"
        original.id = try #require(await view.controller.add(original))
        var unsaved = original
        unsaved.pattern = "unsaved.example.com"
        var dismissed = false
        let editor = view.editor(for: unsaved, isNew: false) { dismissed = true }
        let persistence = editor.cancel()
        #expect(dismissed)
        #expect(persistence == nil)
        await persistence?.value
        let rows = try await view.controller.store.routingRules()
        try #require(rows.count == 1)
        #expect(RouteRule.decode(rows[0]) == original)
    }
}

@MainActor
@Test func inAppRoutingIsOptIn() async throws {
    let store = try BrowserStore.inMemory()
    let tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-route2"))
    await tabs.start()
    let home = try #require(tabs.activeSpace)
    let work = try await store.createSpace(name: "Work", profileID: home.profileID, placement: .bottom)
    await waitFor { tabs.spaces.count == 2 }
    let controller = RoutingController(tabs: tabs)
    controller.install(router: ExternalLinkRouter())
    await controller.add(RouteRule(match: .domain, pattern: "figma.com", space: work.id))
    await waitFor { controller.rules.count == 1 }

    let openerID = try #require(await tabs.openTab(URL(string: "https://mail.example/")!))
    let opener = try #require(tabs.liveTab(for: openerID) as? FakeTab)
    let figma = URL(string: "https://figma.com/file/1")!

    // Off by default: the new tab opens beside the opener in Home.
    opener.simulateNewTab(figma)
    await waitFor { tabs.contents.flattened.count == 2 }
    #expect(tabs.activeSpaceID == home.id)

    controller.setRoutesInApp(true)
    opener.simulateNewTab(figma)
    await waitFor { tabs.activeSpaceID == work.id && !tabs.contents.flattened.isEmpty }
    #expect(tabs.activeSpaceID == work.id)
    #expect(tabs.contents.flattened.contains { $0.currentURL?.contains("figma.com") == true })
    #expect(try await store.setting(RoutingController.inAppKey, as: Bool.self) == true)
    controller.stop()
    tabs.stop()
}
