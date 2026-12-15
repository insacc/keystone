import AppShell
import DesignSystem
import EngineKit
import SwiftUI

/// Find in page: a small native bar at the page's top-right.
@MainActor
@Observable
final class FindModel {
    static let overlayID = "essentials.find"

    var query = "" {
        didSet { if query != oldValue { Task { await search(forward: true, restart: true) } } }
    }
    var matchCase = false {
        didSet { if matchCase != oldValue { Task { await search(forward: true, restart: true) } } }
    }
    private(set) var result = FindResult(matchCount: 0, activeMatch: 0)
    private(set) var focusRequest = 0
    @ObservationIgnored var tab: () -> (any EngineTab)?
    @ObservationIgnored var onClose: (() -> Void)?
    /// Bumped per search so stale answers are dropped.
    @ObservationIgnored private var generation = 0

    init(tab: @escaping () -> (any EngineTab)?) {
        self.tab = tab
    }

    var label: String {
        guard !query.isEmpty else { return "" }
        return result.matchCount == 0 ? "No matches" : "\(result.activeMatch) of \(result.matchCount)"
    }

    func opened() {
        focusRequest += 1
        if !query.isEmpty { Task { await search(forward: true, restart: true) } }
    }

    /// Enter: next match; Shift+Enter: previous.
    func next() async { await search(forward: true, restart: false) }
    func previous() async { await search(forward: false, restart: false) }

    func search(forward: Bool, restart: Bool) async {
        guard let tab = tab() else { return }
        generation += 1
        let current = generation
        if query.isEmpty {
            tab.stopFind(clearSelection: true)
            result = FindResult(matchCount: 0, activeMatch: 0)
            return
        }
        if restart { tab.stopFind(clearSelection: false) }
        let found = await tab.find(query, forward: forward, matchCase: matchCase)
        if current == generation { result = found }
    }

    func close() {
        tab()?.stopFind(clearSelection: false)
        onClose?()
    }
}

struct FindBarView: View {
    static let size = CGSize(width: 360, height: 40)
    static let buttonSize = CGSize(width: 22, height: 22)

    @Bindable var model: FindModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in page", text: $model.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .accessibilityIdentifier("find-field")
                .onKeyPress(.escape) { model.close(); return .handled }
                .onKeyPress(keys: [.return], phases: .down) { press in
                    let backwards = press.modifiers.contains(.shift)
                    Task { backwards ? await model.previous() : await model.next() }
                    return .handled
                }
            Text(model.label)
                .font(.caption.monospacedDigit())
                .foregroundStyle(model.result.matchCount == 0 && !model.query.isEmpty ? .red : .secondary)
                .fixedSize()
            Toggle(isOn: $model.matchCase) { Text("Aa") }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Match Case")
            ChromeIconButton("chevron.up", label: "Previous (⇧↩)", size: Self.buttonSize, pointSize: 11) {
                Task { await model.previous() }
            }
            ChromeIconButton("chevron.down", label: "Next (↩)", size: Self.buttonSize, pointSize: 11) {
                Task { await model.next() }
            }
            ChromeIconButton("xmark", label: "Close (Esc)", size: Self.buttonSize, pointSize: 11) { model.close() }
        }
        .padding(.horizontal, 10)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(.regularMaterial)
        .onChange(of: model.focusRequest, initial: true) { focused = true }
    }
}
