import AppKit
import DesignSystem
import SwiftUI

/// The floating command bar: a field and grouped results on a blurred card.
struct CommandBarView: View {
    static let width: CGFloat = 640
    static let maxHeight: CGFloat = 470

    @Bindable var model: CommandBarModel
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            card
            Spacer(minLength: 0)  // the rest of the panel is transparent and click-through
        }
        .frame(width: Self.width, height: Self.maxHeight, alignment: .top)
    }

    private var card: some View {
        VStack(spacing: 0) {
            field
            if !model.results.isEmpty {
                Divider()
                resultList
            }
        }
        // Arc's bar is a near-solid system surface (white in light, dark grey in dark),
        // not a grey blur of the page behind it.
        .background(Color(nsColor: .textBackgroundColor).opacity(0.82))
        .background(VisualEffectBackground())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
        // The blur must fade out inside the panel's 24 pt margin, or the panel edge cuts it
        // into a visible rectangle.
        .shadow(color: .black.opacity(0.22), radius: 9, y: 5)
        .padding(.horizontal, 24)
        .padding(.top, 12)
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: model.mode == .newTab ? "plus.magnifyingglass" : "arrow.right.circle")
                .foregroundStyle(.secondary)
            TextField(model.mode == .newTab ? "Search or enter address" : "Enter address", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 18))
                .focused($fieldFocused)
                .accessibilityIdentifier("command-bar-field")
                .onKeyPress(.downArrow) { model.moveSelection(1); return .handled }
                .onKeyPress(.upArrow) { model.moveSelection(-1); return .handled }
                .onKeyPress(.tab) { model.autocomplete(); return .handled }
                .onKeyPress(keys: [.rightArrow], phases: .down) { press in acceptSuggestion(press) }
                .onKeyPress(.escape) { model.close(); return .handled }
                .onKeyPress(keys: [.return], phases: .down) { press in
                    let background = press.modifiers.contains(.command)
                    Task { await model.activateSelection(background: background) }
                    return .handled
                }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .onChange(of: model.focusRequest, initial: true) { fieldFocused = true }
    }

    /// → at the end of the text takes the highlighted URL; anywhere else it moves the caret.
    private func acceptSuggestion(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.shift, .control, .option, .command]),
              let editor = NSApp.keyWindow?.firstResponder as? NSTextView, !editor.hasMarkedText(),
              model.acceptWithRightArrow(selectedRange: editor.selectedRange(),
                                         textLength: editor.string.utf16.count) else { return .ignored }
        DispatchQueue.main.async {
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        }
        return .handled
    }

    private var resultList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.results.enumerated()), id: \.element.id) { index, result in
                        if let title = header(at: index) {
                            Text(title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                                .padding(.bottom, 2)
                        }
                        ResultRow(result: result, isSelected: index == model.selection)
                            .id(result.id)
                            .contentShape(Rectangle())
                            .onTapGesture { Task { await model.activate(result) } }
                            .onHover { if $0 { model.selection = index } }
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(maxHeight: Self.maxHeight - 70)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: model.selection) { proxy.scrollTo(model.results[safe: model.selection]?.id) }
        }
    }

    private func header(at index: Int) -> String? {
        let heading = model.results[index].heading
        guard index == 0 || model.results[index - 1].heading != heading else { return nil }
        return heading
    }
}

private struct ResultRow: View {
    let result: CommandBarResult
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.title).lineLimit(1)
                if !result.subtitle.isEmpty, result.group != .commands {
                    Text(result.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if result.group == .commands, !result.subtitle.isEmpty {
                Text(result.subtitle).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if isSelected, case .switchToTab = result.kind {
                Text("Switch to Tab").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        // The selection follows the pointer, so it is the row's hover: the active
        // space's accent, with the shared row radius and timing.
        .background(RoundedRectangle(cornerRadius: Interaction.rowCornerRadius)
            .fill(isSelected ? Color(nsColor: Palette.accent).opacity(0.22) : .clear))
        .animation(Interaction.animation, value: isSelected)
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    /// Pages show their site's favicon (like the sidebar); everything else its symbol.
    @ViewBuilder private var icon: some View {
        if let page = result.pageURL, let image = FaviconCache.shared.image(for: result.faviconURL, page: page) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            Image(systemName: result.icon)
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
