import AppKit
import AppShell
import BrowserCore
import EngineKit
@testable import Extras
import Foundation
import Testing

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
private struct Harness {
    let store: BrowserStore
    let tabs: TabManager
    let registry = FeatureRegistry()
    let notes: NotesComponents

    init(store: BrowserStore? = nil) async throws {
        self.store = try store ?? BrowserStore.inMemory()
        tabs = TabManager(store: self.store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-notes"))
        notes = NotesComponents(tabs: tabs)
        notes.install(in: registry)
        await tabs.start()
    }
}

// MARK: Feedback

private let testEnvironment = Feedback.Environment(appVersion: "1.2 (34)", macOSVersion: "15.2.0",
                                                   architecture: "Apple silicon")

private func report(email: String = "", screenshot: Data? = nil) -> FeedbackReport {
    FeedbackReport(kind: .bug, message: "It broke\nbadly", email: email, screenshot: screenshot,
                   environment: testEnvironment)
}

@Test func feedbackDestinationReadsASentryDSN() throws {
    let destination = try #require(FeedbackDestination(dsn: "https://abc123@o1.ingest.us.sentry.io/42"))
    #expect(destination.publicKey == "abc123")
    #expect(destination.endpoint.absoluteString == "https://o1.ingest.us.sentry.io/api/42/envelope/")
    for bad in ["", "$(KEYSTONE_FEEDBACK_DSN)", "https://o1.ingest.sentry.io/42", "https://abc@host/", "ftp://abc@host/1"] {
        #expect(FeedbackDestination(dsn: bad) == nil, "\(bad)")
    }
}

@Test func feedbackEnvelopeHoldsOnlyWhatTheUserSent() throws {
    let sender = FeedbackSender(destination: try #require(FeedbackDestination(dsn: "https://abc123@sentry.example/42")))
    let picture = Data([0xFF, 0xD8, 0x0A, 0x0A, 0xFF])
    let request = try sender.request(for: report(email: "a@b.co", screenshot: picture), id: UUID(), date: Date())
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "X-Sentry-Auth")?.contains("sentry_key=abc123") == true)

    // Walk the envelope the way Sentry does: a header line, then `length` bytes per item.
    var rest = try #require(request.httpBody)[...]
    func line() throws -> [String: Any] {
        let end = try #require(rest.firstIndex(of: 0x0A))
        defer { rest = rest[(end + 1)...] }
        return try #require(try JSONSerialization.jsonObject(with: Data(rest[..<end])) as? [String: Any])
    }
    func payload(_ header: [String: Any]) throws -> Data {
        let length = try #require(header["length"] as? Int)
        defer { rest = rest.dropFirst(length + 1) }
        return Data(rest.prefix(length))
    }
    let envelope = try line()
    let item = try line()
    #expect(item["type"] as? String == "feedback")
    let event = try #require(try JSONSerialization.jsonObject(with: payload(item)) as? [String: Any])
    #expect(event["event_id"] as? String == envelope["event_id"] as? String)
    #expect(Set(event.keys) == ["event_id", "timestamp", "platform", "level", "release", "tags", "contexts", "sdk"])
    let feedback = try #require((event["contexts"] as? [String: [String: String]])?["feedback"])
    #expect(feedback == ["message": "It broke\nbadly", "contact_email": "a@b.co"])
    let settings = (event["sdk"] as? [String: Any])?["settings"] as? [String: String]
    #expect(settings == ["infer_ip": "never"])
    let attachment = try line()
    #expect(attachment["filename"] as? String == "screenshot.jpg")
    #expect(try payload(attachment) == picture)
    #expect(rest.isEmpty)
}

@Test func feedbackSendReportsWhatWentWrong() async throws {
    let destination = try #require(FeedbackDestination(dsn: "https://abc123@sentry.example/42"))
    func outcome(_ status: Int, _ headers: [String: String] = [:]) async -> FeedbackError? {
        let sender = FeedbackSender(destination: destination) { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        do throws(FeedbackError) {
            try await sender.send(report())
            return nil
        } catch {
            return error
        }
    }
    #expect(await outcome(200) == nil)
    #expect(await outcome(200, ["X-Sentry-Rate-Limits": "60:error;transaction:key"]) == nil)
    #expect(await outcome(200, ["X-Sentry-Rate-Limits": "60:error:key, 60:feedback:organization"]) == .tooMany)
    #expect(await outcome(200, ["X-Sentry-Rate-Limits": "60::organization"]) == .tooMany)
    #expect(await outcome(429) == .tooMany)
    #expect(await outcome(403) == .rejected)
    let offline = FeedbackSender(destination: destination) { _ in throw URLError(.notConnectedToInternet) }
    await #expect(throws: FeedbackError.offline) { try await offline.send(report()) }
}

@MainActor
@Test func feedbackFormKeepsTheTextUntilItIsSent() async {
    let failing = FeedbackModel(environment: testEnvironment) { _ throws(FeedbackError) in throw .offline }
    #expect(!failing.canSend, "nothing written yet")
    failing.message = "  Tabs vanish  "
    failing.email = "not an email"
    #expect(!failing.canSend)
    failing.email = ""
    failing.message = String(repeating: "a", count: FeedbackReport.messageLimit + 1)
    #expect(!failing.canSend)
    failing.message = "  Tabs vanish  "
    await failing.submit()
    #expect(failing.phase == .failed(FeedbackError.offline.message))
    #expect(failing.message == "  Tabs vanish  ")
    failing.begin(.feedback)
    #expect(failing.message == "  Tabs vanish  ", "reopening keeps the draft")

    let (reports, continuation) = AsyncStream.makeStream(of: FeedbackReport.self)
    let model = FeedbackModel(environment: testEnvironment) { report throws(FeedbackError) in continuation.yield(report) }
    model.capture = { Data([1]) }
    model.message = " Tabs vanish "
    await model.setScreenshotAttached(true)
    await model.setScreenshotAttached(false)
    await model.submit()
    #expect(model.phase == .sent)
    #expect(model.message.isEmpty)
    var iterator = reports.makeAsyncIterator()
    let sent = await iterator.next()
    #expect(sent == FeedbackReport(kind: .bug, message: "Tabs vanish", email: "", screenshot: nil,
                                   environment: testEnvironment))
}

/// Without a destination, reports go to a prefilled GitHub issue carrying only the app and OS versions.
@Test func feedbackOpensAPrefilledGitHubIssue() throws {
    let environment = Feedback.Environment(appVersion: "1.2 (34)", macOSVersion: "15.2.0", architecture: "Apple silicon")
    let url = Feedback.issueURL(.bug, environment: environment)
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(components.scheme == "https")
    #expect(components.host == "github.com")
    #expect(components.path == "/insacc/keystone/issues/new")
    let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    #expect(query["title"] == "Bug: ")
    #expect(query["labels"] == "bug")
    let body = try #require(query["body"])
    #expect(body.contains("**Steps to reproduce**"))
    #expect(body.hasSuffix("Keystone 1.2 (34) · macOS 15.2.0 · Apple silicon\n"))
    #expect(Feedback.issueURL(.feedback, environment: environment).absoluteString.contains("labels=feedback"))
}

@MainActor
@Test func feedbackCommandsOpenTheIssueInANewTab() async throws {
    let harness = try await Harness()
    Feedback.register(in: harness.registry, tabs: harness.tabs)
    let bug = try #require(harness.registry.commands.command("feedback.bug"))
    #expect(bug.title == "Report a Bug\u{2026}")
    #expect(bug.menu == .help)
    #expect(harness.registry.commands.command("feedback.feedback")?.title == "Send Feedback\u{2026}")
    #expect(harness.registry.commands.perform("feedback.bug"))
    let opened = { harness.tabs.contents.today.last?.item.currentURL ?? "" }
    await waitFor { opened().contains("github.com/insacc/keystone/issues/new") }
    #expect(opened().contains("github.com/insacc/keystone/issues/new"))
}

@MainActor
@Test func installsIntoRegistry() {
    let registry = FeatureRegistry()
    registry.install(ExtrasFeature())
    #expect(registry.installedFeatureIDs == [ExtrasFeature.id])
}

@MainActor
@Test func noteContentKeepsRichTextAndATitle() {
    let text = NSMutableAttributedString(string: "  \nGroceries list\nmilk\neggs",
                                         attributes: [.font: NSFont.systemFont(ofSize: 15)])
    text.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 15), range: NSRange(location: 3, length: 9))
    let content = NoteContent(text)
    #expect(content.title == "Groceries list")
    #expect(content.excerpt == "milk eggs")
    let decoded = NoteContent.decode(content.payload)
    #expect(decoded == content)
    let font = decoded.attributed.attribute(.font, at: 4, effectiveRange: nil) as? NSFont
    #expect(font.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true, "bold survives")
    #expect(NoteContent(NSAttributedString(string: String(repeating: "a", count: 80))).title.count == 60)
    #expect(NoteContent.decode(nil) == .empty)
}

/// A new note starts on a large title line; Return continues in body text.
@MainActor
@Test func newNoteStartsWithATitleLine() {
    let editor = NoteEditorView(noteID: SidebarItemID(), content: .empty) { _ in }
    let text = editor.textView
    #expect(text is NoteTextView)
    #expect((text.typingAttributes[.font] as? NSFont)?.pointSize == NoteTextView.titleFont.pointSize)
    text.insertText("Groceries", replacementRange: text.selectedRange())
    #expect(editor.textView(text, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect((text.typingAttributes[.font] as? NSFont)?.pointSize == NoteTextView.bodyFont.pointSize)
    text.insertText("milk", replacementRange: text.selectedRange())
    #expect(NoteContent(text.textStorage ?? NSTextStorage()).title == "Groceries")
    // A note that already has text opens in body text.
    let existing = NoteEditorView(noteID: SidebarItemID(), content: NoteContent(NSAttributedString(string: "x"))) { _ in }
    #expect((existing.textView.typingAttributes[.font] as? NSFont)?.pointSize == NoteTextView.bodyFont.pointSize)
}

/// Acceptance: create a note, type formatted text, restart, still there;
/// find it from the command bar; pin it and put it in a folder.
@MainActor
@Test func notesPersistSearchAndBehaveLikeTabs() async throws {
    let store = try BrowserStore.inMemory()
    var harness = try await Harness(store: store)
    #expect(harness.registry.commands.command("note.new")?.shortcut == KeyboardShortcut("n", modifiers: [.command, .control]))
    #expect(harness.registry.shortcuts.conflicts.isEmpty)

    let id = try #require(await harness.notes.newNote())
    #expect(harness.tabs.activeItemID == id)
    #expect(harness.tabs.activeTab == nil)
    let editor = try #require(harness.registry.pageContent?(id) as? NoteEditorView)
    #expect(harness.registry.pageContent?(id) === editor, "the same editor comes back")

    // Type, then make a body word bold (the title line already is).
    editor.textView.insertText("Launch plan", replacementRange: NSRange(location: 0, length: 0))
    _ = editor.textView(editor.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    editor.textView.insertText("Ship Phase 18 notes", replacementRange: editor.textView.selectedRange())
    editor.textView.setSelectedRange(NSRange(location: 12, length: 4))
    editor.toggleTrait(.boldFontMask)
    editor.flush()
    await waitFor { harness.tabs.item(id)?.title == "Launch plan" }
    #expect(harness.tabs.item(id)?.title == "Launch plan", "the sidebar title follows the first line")

    // Restart: a new TabManager and feature on the same store.
    harness.tabs.stop()
    harness = try await Harness(store: store)
    await waitFor { harness.tabs.item(id) != nil }
    await harness.tabs.activate(id)
    let reopened = try #require(harness.registry.pageContent?(id) as? NoteEditorView)
    #expect(reopened.textView.string == "Launch plan\nShip Phase 18 notes")
    let font = reopened.textView.textStorage?.attribute(.font, at: 13, effectiveRange: nil) as? NSFont
    #expect(font.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true)

    // The command bar finds it by its text.
    let provider = try #require(harness.registry.commandBarProviders.providers.first { $0.id == "notes" })
    let items = await provider.load()
    let hit = try #require(items.first { $0.id == id.rawValue })
    #expect(hit.title == "Launch plan")
    #expect(hit.url?.contains("Phase 18") == true, "the body is searchable")
    await harness.tabs.activate(try #require(await harness.tabs.openTab(URL(string: "https://a.example")!)))
    hit.action()
    await waitFor { harness.tabs.activeItemID == id }
    #expect(harness.tabs.activeItemID == id)

    // Pin it, then fold it into a folder in Pinned.
    try await store.pin(id)
    let space = try #require(harness.tabs.activeSpaceID)
    let folder = try await store.insertItem(SidebarItem(spaceID: space, kind: .folder, section: .pinned, title: "Plans",
                                                        sortKey: ""), placement: .top)
    try await store.moveItem(id, to: space, section: .pinned, parent: folder.id, placement: .bottom)
    await waitFor { harness.tabs.item(id)?.parentID == folder.id }
    #expect(harness.tabs.item(id)?.section == .pinned)
    #expect(harness.tabs.item(id)?.parentID == folder.id)
    #expect(try await store.item(id)?.payload != nil, "moving keeps the text")

    // Delete (confirmed).
    #expect(harness.registry.sidebarItemMenu.items(for: try #require(harness.tabs.item(id))).map(\.title) == ["Delete Note…"])
    await harness.notes.delete(id)
    #expect(try await store.item(id) == nil)
    harness.tabs.stop()
}

@MainActor
@Test func notesLeaveOtherPageContentAlone() async throws {
    let registry = FeatureRegistry()
    let other = NSView()
    registry.pageContent = { _ in other }  // e.g. Split View, installed earlier
    let store = try BrowserStore.inMemory()
    let tabs = TabManager(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-notes2"))
    NotesComponents(tabs: tabs).install(in: registry)
    await tabs.start()
    let tab = try #require(await tabs.openTab(URL(string: "https://a.example")!))
    #expect(registry.pageContent?(tab) === other)
    tabs.stop()
}
