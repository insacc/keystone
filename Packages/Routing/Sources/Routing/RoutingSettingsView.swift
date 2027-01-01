import BrowserCore
import SwiftUI

/// Settings › Links › Air Traffic Control: the ordered rules, a URL tester and the
/// in-app routing option, as one row of the card.
struct RoutingSettingsView: View {
    let controller: RoutingController

    private struct RuleEditorItem: Identifiable {
        let rule: RouteRule
        let isNew: Bool
        var id: RoutingRuleID { rule.id }
    }

    @State private var editing: RuleEditorItem?
    @State private var testURL = ""

    private var spaces: [Space] { controller.tabs.spaces }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Links from other apps go to the first matching rule's space. Drag to reorder.")
                .font(.callout)
                .foregroundStyle(.secondary)
            List {
                ForEach(controller.rules) { rule in
                    row(rule)
                }
                .onMove { source, destination in Task { await controller.move(from: source, to: destination) } }
            }
            .frame(minHeight: 160)
            .overlay {
                if controller.rules.isEmpty {
                    Text("No rules yet").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Add Rule…") {
                    let rule = RouteRule(match: .domain, pattern: "",
                                         space: controller.tabs.activeSpaceID ?? spaces.first?.id ?? SpaceID(""))
                    editing = RuleEditorItem(rule: rule, isNew: true)
                }
                .disabled(spaces.isEmpty)
                Spacer()
            }
            tester
            Toggle("Also route links clicked inside other spaces", isOn: Binding(
                get: { controller.routesInApp },
                set: { controller.setRoutesInApp($0) }))
        }
        .padding(.vertical, 4)
        .sheet(item: $editing) { item in
            editor(for: item.rule, isNew: item.isNew) { editing = nil }
        }
    }

    func editor(for rule: RouteRule, isNew: Bool, dismiss: @escaping () -> Void) -> RuleEditor {
        RuleEditor(rule: rule, spaces: spaces, isNew: isNew) { saved in
            defer { dismiss() }
            guard let saved else { return nil }
            return Task {
                if isNew { await controller.add(saved) } else { await controller.update(saved) }
            }
        }
    }

    private func row(_ rule: RouteRule) -> some View {
        HStack {
            Toggle("", isOn: Binding(get: { rule.enabled }, set: { enabled in
                var updated = rule
                updated.enabled = enabled
                Task { await controller.update(updated) }
            }))
            .labelsHidden()
            .toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(rule.match.title) \u{201C}\(rule.pattern)\u{201D}").lineLimit(1)
                Text(destinationText(rule)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Edit") {
                editing = RuleEditorItem(rule: rule, isNew: false)
            }
            .controlSize(.small)
            Button(role: .destructive) {
                Task { await controller.delete(rule.id) }
            } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Delete rule")
        }
        .opacity(rule.enabled ? 1 : 0.55)
    }

    private func destinationText(_ rule: RouteRule) -> String {
        let name = spaces.first { $0.id == rule.space }?.name ?? "a deleted space"
        return rule.openIn == .quickWindow ? "→ Quick Window" : "→ \(name)"
    }

    private var tester: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Test a URL", text: $testURL).textFieldStyle(.roundedBorder)
            if let url = URL(string: testURL.contains("://") ? testURL : "https://\(testURL)"), !testURL.isEmpty {
                if let rule = controller.match(url) {
                    Text("Matches \u{201C}\(rule.pattern)\u{201D} \(destinationText(rule))")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else {
                    Text("No rule matches: the Links setting decides").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Add or edit one rule.
struct RuleEditor: View {
    @State var rule: RouteRule
    let spaces: [Space]
    let isNew: Bool
    let finish: (RouteRule?) -> Task<Void, Never>?

    @discardableResult
    func save(_ saved: RouteRule) -> Task<Void, Never>? { finish(saved) }

    @discardableResult
    func cancel() -> Task<Void, Never>? { finish(nil) }

    var body: some View {
        Form {
            Picker("Match", selection: $rule.match) {
                ForEach(RouteRule.Match.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            TextField(placeholder, text: $rule.pattern)
            Picker("Open in", selection: $rule.openIn) {
                Text("A tab in a space").tag(RouteRule.OpenIn.tab)
                Text("A Quick Window").tag(RouteRule.OpenIn.quickWindow)
            }
            Picker("Space", selection: $rule.space) {
                ForEach(spaces, id: \.id) { Text($0.name).tag($0.id) }
            }
            .disabled(rule.openIn == .quickWindow)
            Toggle("Enabled", isOn: $rule.enabled)
            if !rule.isValid, !rule.pattern.isEmpty {
                Text("That regular expression is not valid.").font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { cancel() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { save(rule) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!rule.isValid)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private var placeholder: String {
        switch rule.match {
        case .domain: "figma.com"
        case .urlContains: "/meeting/"
        case .regex: "^https://.*\\.atlassian\\.net/"
        }
    }
}
