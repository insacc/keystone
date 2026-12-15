import AppKit
import AppShell
import BrowserCore
import EngineKit
import SwiftUI

/// Permission prompts (camera, microphone, location, notifications, clipboard,
/// screen sharing…) with decisions remembered per site and profile.
@MainActor
@Observable
final class PermissionsController {
    static let settingKey = "essentials.sitePermissions"
    static let overlayID = "essentials.permission"

    struct Remembered: Identifiable, Hashable {
        var profile: String
        var origin: String
        var kind: PermissionKind
        var decision: PermissionDecision
        var id: String { PermissionsController.key(profile: profile, origin: origin, kind: kind) }
    }

    struct Answer: Equatable {
        var decision: PermissionDecision
        var remember: Bool
    }

    /// profile id → "origin|kind" → decision.
    private(set) var decisions: [String: [String: PermissionDecision]] = [:]
    @ObservationIgnored private let store: BrowserStore
    @ObservationIgnored private var loaded = false
    /// Asks the user; nil means dismissed. Replaced in tests.
    @ObservationIgnored var ask: (PermissionRequest) async -> Answer?
    /// Requests wait for the prompt in front of them.
    @ObservationIgnored private var queue: Task<Void, Never>?
    /// Engine permission stores already loaded and watched, by profile id.
    @ObservationIgnored private var attached: [String: PermissionStore] = [:]
    @ObservationIgnored private var applyingSaved = false

    init(store: BrowserStore, overlays: OverlayHost?) {
        self.store = store
        ask = { request in await PermissionsController.prompt(request, overlays: overlays) }
    }

    nonisolated static func key(profile: String, origin: String, kind: PermissionKind) -> String {
        "\(profile)|\(origin)|\(kind.rawValue)"
    }

    private static func entryKey(origin: String, kind: PermissionKind) -> String { "\(origin)|\(kind.rawValue)" }

    var remembered: [Remembered] {
        decisions.flatMap { profile, entries in
            entries.compactMap { key, decision -> Remembered? in
                let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
                guard parts.count == 2, let kind = PermissionKind(rawValue: parts[1]) else { return nil }
                return Remembered(profile: profile, origin: parts[0], kind: kind, decision: decision)
            }
        }
        .sorted { ($0.origin, $0.kind.rawValue) < ($1.origin, $1.kind.rawValue) }
    }

    func load() async {
        guard !loaded else { return }
        loaded = true
        decisions = (try? await store.setting(Self.settingKey, as: [String: [String: PermissionDecision]].self)) ?? [:]
    }

    func remembered(profile: String, origin: String, kind: PermissionKind) -> PermissionDecision? {
        decisions[profile]?[Self.entryKey(origin: origin, kind: kind)]
    }

    /// Loads a profile's remembered decisions into the engine's PermissionStore and
    /// saves every later change to it, whoever makes it (prompts, site controls).
    func attach(_ profile: any EngineProfile) async {
        await load()
        let permissions = profile.permissions
        guard attached[profile.id] !== permissions else { return }
        attached[profile.id] = permissions
        let id = profile.id
        applyingSaved = true
        for (key, decision) in decisions[id] ?? [:] {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let kind = PermissionKind(rawValue: parts[1]) else { continue }
            permissions.set(decision, for: parts[0], kind: kind)
        }
        applyingSaved = false
        permissions.onChange = { [weak self, weak permissions] key in
            guard let self, let permissions, !self.applyingSaved else { return }
            if let key {
                let entry = Self.entryKey(origin: key.origin, kind: key.kind)
                self.decisions[id, default: [:]][entry] = permissions.decision(for: key.origin, kind: key.kind)
            } else {
                self.decisions[id] = nil
            }
            Task { await self.save() }
        }
    }

    /// The `TabEventHooks.permission` handler.
    func decide(_ tab: any EngineTab, _ request: PermissionRequest) async -> PermissionDecision? {
        await attach(tab.profile)
        let profile = tab.profile.id
        let known = request.kinds.map { remembered(profile: profile, origin: request.origin, kind: $0) }
        if !known.isEmpty, known.allSatisfy({ $0 != nil }) {
            let decision: PermissionDecision = known.contains(.deny) ? .deny : .allow
            for kind in request.kinds { tab.profile.permissions.set(decision, for: request.origin, kind: kind) }
            return decision
        }
        let previous = queue
        let answer: Answer? = await withCheckedContinuation { continuation in
            queue = Task { @MainActor in
                await previous?.value
                continuation.resume(returning: await ask(request))
            }
        }
        guard let answer else { return .deny }
        if answer.remember {
            for kind in request.kinds {
                tab.profile.permissions.set(answer.decision, for: request.origin, kind: kind)
                decisions[profile, default: [:]][Self.entryKey(origin: request.origin, kind: kind)] = answer.decision
            }
            await save()
        }
        return answer.decision
    }

    func forget(_ entry: Remembered) async {
        decisions[entry.profile]?[Self.entryKey(origin: entry.origin, kind: entry.kind)] = nil
        attached[entry.profile]?.set(nil, for: entry.origin, kind: entry.kind)
        await save()
    }

    private func save() async {
        try? await store.setSetting(Self.settingKey, to: decisions)
    }

    // MARK: Prompt

    static func prompt(_ request: PermissionRequest, overlays: OverlayHost?) async -> Answer? {
        guard let overlays else { return nil }
        return await withCheckedContinuation { continuation in
            var finished = false
            let finish: (Answer?) -> Void = { answer in
                guard !finished else { return }
                finished = true
                overlays.hide(overlayID)
                continuation.resume(returning: answer)
            }
            let view = NSHostingView(rootView: PermissionPromptView(request: request, finish: finish))
            // Top-left of the page: next to the sidebar's address field. As tall as its content,
            // which depends on how many permissions the site asks for.
            let size = CGSize(width: PermissionPromptView.width, height: view.fittingSize.height)
            overlays.showView(overlayID, view: view, at: .page(CGRect(origin: CGPoint(x: 10, y: 10), size: size)),
                              options: .init(takesFocus: true, dismissOnOutsideClick: false),
                              onDismiss: { finish(nil) })
        }
    }

    private nonisolated static let titles: [PermissionKind: String] = [
        .camera: "Use your camera",
        .microphone: "Use your microphone",
        .screenCapture: "Share your screen",
        .geolocation: "Know your location",
        .notifications: "Show notifications",
        .clipboard: "See text and images copied to the clipboard",
        .midi: "Use MIDI devices",
        .storageAccess: "Use cookies and site data while embedded",
        .windowManagement: "Manage windows on all your displays",
        .localFonts: "Use fonts installed on this Mac",
        .idleDetection: "Know when you're actively using this device",
        .protectedMedia: "Play protected content",
    ]

    nonisolated static func title(for kind: PermissionKind) -> String {
        titles[kind] ?? "Use a device or feature"
    }

    nonisolated static func icon(for kind: PermissionKind) -> String {
        switch kind {
        case .camera: "video"
        case .microphone: "mic"
        case .screenCapture: "rectangle.dashed.badge.record"
        case .geolocation: "location"
        case .notifications: "bell"
        case .clipboard: "doc.on.clipboard"
        default: "lock.shield"
        }
    }
}

private struct PermissionPromptView: View {
    static let width: CGFloat = 360

    let request: PermissionRequest
    let finish: (PermissionsController.Answer?) -> Void
    @State private var remember = true

    private var kinds: [PermissionKind] { request.kinds.sorted { $0.rawValue < $1.rawValue } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(host) wants to").font(.title3.weight(.semibold)).lineLimit(2)
            ForEach(kinds, id: \.self) { kind in
                Label(PermissionsController.title(for: kind), systemImage: PermissionsController.icon(for: kind))
                    .font(.system(size: 14))
            }
            Toggle("Remember for this site", isOn: $remember)
            HStack {
                Spacer()
                Button("Block") { finish(.init(decision: .deny, remember: remember)) }
                    .keyboardShortcut(.cancelAction)
                Button("Allow") { finish(.init(decision: .allow, remember: remember)) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        // Fills the panel if its frame is rounded up, so no unpainted edge shows.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial)
    }

    private var host: String { URL(string: request.origin)?.host() ?? request.origin }
}
