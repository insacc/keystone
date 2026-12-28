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

@Test func feedbackDestinationIsAnOrbitProject() throws {
    let destination = try #require(FeedbackDestination(projectId: " proj_42 "))
    #expect(destination.projectId == "proj_42")
    #expect(destination.endpoint.absoluteString == "https://api.stackwire.app/v1/feedback/")
    let local = try #require(FeedbackDestination(projectId: "p", baseURL: URL(string: "http://localhost:3000")!))
    #expect(local.endpoint.absoluteString == "http://localhost:3000/v1/feedback/")
    for bad in ["", "  ", "$(KEYSTONE_FEEDBACK_PROJECT)", "two words"] {
        #expect(FeedbackDestination(projectId: bad) == nil, "\(bad)")
    }
}

@Test func feedbackRequestHoldsOnlyWhatTheUserSent() throws {
    let sender = FeedbackSender(destination: try #require(FeedbackDestination(projectId: "proj_42")))
    let picture = Data([0xFF, 0xD8, 0xFF])
    let request = try sender.request(for: report(email: "a@b.co", screenshot: picture))
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "X-Project-Id") == "proj_42")
    #expect(request.value(forHTTPHeaderField: "X-Project-Secret") == nil)
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    let data = try #require(request.httpBody)
    let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(body.keys) == ["kind", "message", "email", "platform", "app_version", "metadata"])
    #expect(body["kind"] as? Int == 2)  // Orbit's FeedbackKind.bug
    #expect(body["message"] as? String == "It broke\nbadly")
    #expect(body["email"] as? String == "a@b.co")
    #expect(body["platform"] as? Int == 1)  // Orbit's Platform.macos
    #expect(body["app_version"] as? String == "1.2 (34)")
    #expect(body["metadata"] as? [String: String] == ["macos": "15.2.0", "arch": "Apple silicon"])

    let anonymous = try #require(try JSONSerialization.jsonObject(with: try sender.request(for: report()).httpBody!)
        as? [String: Any])
    #expect(anonymous["email"] == nil)
    var idea = report()
    idea.kind = .feedback
    let ideaBody = try JSONSerialization.jsonObject(with: try sender.request(for: idea).httpBody!) as? [String: Any]
    #expect(ideaBody?["kind"] as? Int == 1)
}

@Test func feedbackSendReportsWhatWentWrong() async throws {
    let destination = try #require(FeedbackDestination(projectId: "proj_42"))
    func outcome(_ status: Int) async -> FeedbackError? {
        let sender = FeedbackSender(destination: destination) { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        do throws(FeedbackError) {
            try await sender.send(report())
            return nil
        } catch {
            return error
        }
    }
    #expect(await outcome(200) == nil)
    #expect(await outcome(202) == nil)
    #expect(await outcome(429) == .tooMany)
    #expect(await outcome(403) == .rejected)
    #expect(await outcome(500) == .rejected)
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
@Test func fundingIsHiddenWithoutAPaymentURL() async throws {
    let harness = try await Harness()
    Funding.register(in: harness.registry, tabs: harness.tabs)
    #expect(harness.registry.commands.command("help.support") == nil)
}

@MainActor
@Test func fundingOpensTheProfileInANewTab() async throws {
    let harness = try await Harness()
    let profile = try #require(URL(string: "https://example.org/coffee"))
    Funding.register(in: harness.registry, tabs: harness.tabs, profile: profile)
    let command = try #require(harness.registry.commands.command("help.support"))
    #expect(command.menu == .help)
    #expect(command.title == "Buy Me a Coffee")
    let count = harness.tabs.contents.today.count
    #expect(harness.registry.commands.perform(command.id))
    await waitFor { harness.tabs.contents.today.count > count }
    #expect(harness.tabs.contents.today.last?.item.currentURL == profile.absoluteString)
}

// MARK: Open-source licenses

@MainActor
@Test func licensesOpenTheBundledPageInANewTab() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ks-licenses-\(UUID().uuidString)")
    let folder = root.appendingPathComponent("Acknowledgements")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("<h1>Licenses</h1>".utf8).write(to: folder.appendingPathComponent("Acknowledgements.html"))
    let bundle = try #require(Bundle(url: root))

    let harness = try await Harness()
    Acknowledgements.register(in: harness.registry, tabs: harness.tabs, bundle: bundle)
    let command = try #require(harness.registry.commands.command("help.licenses"))
    #expect(command.title == "Open-Source Licenses")
    #expect(command.menu == .help)
    #expect(harness.registry.commands.perform("help.licenses"))
    let opened = { harness.tabs.contents.today.last?.item.currentURL ?? "" }
    await waitFor { opened().hasSuffix("Acknowledgements/Acknowledgements.html") }
    #expect(opened().hasPrefix("file://"))
    #expect(opened().hasSuffix("Acknowledgements/Acknowledgements.html"))
}

@MainActor
@Test func noLicensesCommandWithoutTheBundledPage() async throws {
    let empty = FileManager.default.temporaryDirectory.appendingPathComponent("ks-no-licenses-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: empty) }
    let harness = try await Harness()
    Acknowledgements.register(in: harness.registry, tabs: harness.tabs, bundle: try #require(Bundle(url: empty)))
    #expect(harness.registry.commands.command("help.licenses") == nil)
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
@Test func libraryListsSearchesOpensAndDeletesNotes() async throws {
    let harness = try await Harness()
    let library = harness.registry.library
    #expect(library.sections.map(\.id) == ["notes"])
    let model = NotesLibraryModel(components: harness.notes, library: library)
    let space = try #require(harness.tabs.activeSpaceID)
    let work = try await harness.store.createSpace(name: "Work")
    await waitFor { harness.tabs.spaces.count == 2 }
    for (home, title, age) in [(space, "Old", 200.0), (work.id, "Recent", 100.0)] {
        _ = try await harness.store.insertItem(
            SidebarItem(spaceID: home, kind: .note, section: .today, title: title, sortKey: "",
                        createdAt: Date().addingTimeInterval(-age),
                        payload: NoteContent(rtf: "", text: "\(title)\nbody of \(title)").payload), placement: .top)
    }
    await model.load()
    #expect(model.rows.map(\.title) == ["Recent", "Old"], "every space, newest first")
    #expect(model.rows.first?.subtitle == "body of Recent · Work")
    model.query = "BODY old"
    #expect(model.rows.map(\.title) == ["Old"])
    model.query = ""

    // Typed but not saved yet: the list shows what is on screen.
    library.show("notes")
    await model.create()
    let created = try #require(harness.tabs.activeItemID)
    let editor = try #require(harness.registry.pageContent?(created) as? NoteEditorView)
    editor.textView.insertText("Fresh", replacementRange: NSRange(location: 0, length: 0))
    await model.load()
    let fresh = try #require(model.rows.first { $0.id == created })
    #expect(fresh.title == "Fresh")

    // Opening the note already on screen still closes the Library.
    await model.open(fresh)
    #expect(!library.isPresented)

    let old = try #require(model.rows.first { $0.title == "Old" })
    harness.notes.confirm = { _ in false }
    await model.delete(old)
    #expect(model.rows.count == 3)
    harness.notes.confirm = { _ in true }
    await model.delete(old)
    #expect(Set(model.rows.map(\.title)) == ["Fresh", "Recent"])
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
