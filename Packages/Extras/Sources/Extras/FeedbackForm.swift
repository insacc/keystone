import AppKit
import AppShell
import DesignSystem
import SwiftUI

/// What the user is writing. Kept while the app runs, so closing the window
/// or a failed send never loses the text.
@MainActor
@Observable
final class FeedbackModel {
    enum Phase: Equatable {
        case editing, sending, sent
        case failed(String)
    }

    var kind: Feedback.Kind = .bug
    var message = ""
    var email = ""
    private(set) var screenshot: Data?
    private(set) var phase: Phase = .editing
    let environment: Feedback.Environment
    @ObservationIgnored private let send: @Sendable (FeedbackReport) async throws(FeedbackError) -> Void
    /// Takes the browser window's picture. Replaced in tests.
    @ObservationIgnored var capture: @MainActor () async -> Data? = { nil }

    init(environment: Feedback.Environment = .current,
         send: @escaping @Sendable (FeedbackReport) async throws(FeedbackError) -> Void) {
        self.environment = environment
        self.send = send
    }

    private var trimmedMessage: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why the report can't be sent yet, when that needs saying.
    var problem: String? {
        let extra = trimmedMessage.unicodeScalars.count - FeedbackReport.messageLimit
        if extra > 0 { return "That\u{2019}s \(extra) characters too long." }
        if !trimmedEmail.isEmpty, trimmedEmail.wholeMatch(of: /[^@\s]+@[^@\s]+\.[^@\s]+/) == nil {
            return "That email address doesn\u{2019}t look right."
        }
        return nil
    }

    var canSend: Bool { !trimmedMessage.isEmpty && problem == nil && phase != .sending }

    /// Opens the form for `kind`, keeping an unsent draft.
    func begin(_ kind: Feedback.Kind) {
        self.kind = kind
        if phase != .sending { phase = .editing }
    }

    func setScreenshotAttached(_ attached: Bool) async {
        screenshot = attached ? await capture() : nil
    }

    func submit() async {
        guard canSend else { return }
        phase = .sending
        let report = FeedbackReport(kind: kind, message: trimmedMessage, email: trimmedEmail,
                                    screenshot: screenshot, environment: environment)
        do throws(FeedbackError) {
            try await send(report)
            message = ""
            screenshot = nil
            phase = .sent
        } catch {
            phase = .failed(error.message)
        }
    }
}

struct FeedbackView: View {
    @Bindable var model: FeedbackModel
    let close: () -> Void
    @FocusState private var isWriting: Bool

    var body: some View {
        Group {
            if model.phase == .sent { thanks } else { form }
        }
        .padding(20)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var thanks: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 36)).foregroundStyle(.green)
            Text("Thanks, your report was sent.").font(.headline)
            Button("Done", action: close).keyboardShortcut(.defaultAction).padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Kind", selection: $model.kind) {
                Text("Bug").tag(Feedback.Kind.bug)
                Text("Feedback").tag(Feedback.Kind.feedback)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            editor
            TextField("Email (optional, only if you\u{2019}d like a reply)", text: $model.email)
                .textFieldStyle(.roundedBorder)
                .textContentType(.emailAddress)
            if FeedbackSender.supportsAttachments, WindowCapture.isAvailable { screenshot }
            Text("Also sent: \(model.environment.summary). Nothing else from your browser is included.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            footer
        }
        .disabled(model.phase == .sending)
        .onAppear { isWriting = true }
    }

    private var editor: some View {
        TextEditor(text: $model.message)
            .font(.body)
            .focused($isWriting)
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(height: 150)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle.continuous(CornerRadius.row))
            .overlay(RoundedRectangle.continuous(CornerRadius.row).strokeBorder(.separator))
            .overlay(alignment: .topLeading) {
                if model.message.isEmpty {
                    Text(model.kind.prompt)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(model.kind.prompt)
    }

    @ViewBuilder private var screenshot: some View {
        Toggle("Attach a picture of the browser window", isOn: Binding(
            get: { model.screenshot != nil },
            set: { wanted in Task { await model.setScreenshotAttached(wanted) } }))
        if let image = model.screenshot.flatMap(NSImage.init(data:)) {
            VStack(alignment: .leading, spacing: 4) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 180)
                    .clipShape(RoundedRectangle.continuous(CornerRadius.control))
                Text("This picture shows your open page and tab names.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        HStack {
            if case let .failed(reason) = model.phase {
                Text(reason).font(.caption).foregroundStyle(.red)
            } else if let problem = model.problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            Spacer()
            if model.phase == .sending { ProgressView().controlSize(.small) }
            Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            Button("Send") { Task { await model.submit() } }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSend)
        }
    }
}

/// The report window. Kept alive by the commands that open it.
@MainActor
final class FeedbackWindow {
    let model: FeedbackModel
    private weak var shell: Shell?
    private var window: NSWindow?

    init(model: FeedbackModel, shell: Shell?) {
        self.model = model
        self.shell = shell
        model.capture = { [weak self] in
            guard let number = self?.shell?.windowController?.window?.windowNumber, number > 0 else { return nil }
            return await WindowCapture.jpeg(windowNumber: number)
        }
    }

    func show(_ kind: Feedback.Kind) {
        model.begin(kind)
        if window == nil {
            let host = NSHostingController(rootView: FeedbackView(model: model) { [weak self] in self?.window?.close() })
            host.sizingOptions = .preferredContentSize
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.title = "Send Feedback"
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        (NSApp as NSApplication?)?.activate()
    }
}
