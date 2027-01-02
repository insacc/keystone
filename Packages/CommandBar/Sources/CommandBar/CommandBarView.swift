import AppKit
import DesignSystem
import SwiftUI

/// The floating command bar: a field and grouped results on a blurred card.
struct CommandBarView: View {
    static let width: CGFloat = 640
    static let maxHeight: CGFloat = 470

    @Bindable var model: CommandBarModel
    var layout: CommandBarLayout = .centered
    @FocusState private var fieldFocused: Bool

    var body: some View {
        if layout == .centered {
            VStack(spacing: 0) {
                card
                Spacer(minLength: 0)  // the rest of the panel is transparent and click-through
            }
            .frame(width: Self.width, height: Self.maxHeight, alignment: .top)
        } else {
            // The panel is sized to the card plus its margins, so the card fills its width.
            VStack(spacing: 0) {
                card
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    /// The card's fixed width when anchored; centred, it takes the view's width.
    private var cardWidth: CGFloat? {
        guard case let .anchored(cardWidth, _) = layout else { return nil }
        return cardWidth
    }

    /// How tall the result list may grow below the field.
    private var listMaxHeight: CGFloat {
        switch layout {
        case .centered: Self.maxHeight - 70
        case let .anchored(_, maxHeight): maxHeight - layout.fieldHeight - 1
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            field
            if !model.results.isEmpty {
                Divider()
                resultList
            }
        }
        .frame(width: cardWidth)
        // Arc's bar is a near-solid system surface (white in light, dark grey in dark),
        // not a grey blur of the page behind it.
        .background(Color(nsColor: .textBackgroundColor).opacity(0.82))
        .background(VisualEffectBackground())
        .clipShape(RoundedRectangle.continuous(CornerRadius.panel))
        .overlay(RoundedRectangle.continuous(CornerRadius.panel).strokeBorder(.separator, lineWidth: 0.5))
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
                .font(.system(size: layout.fieldFontSize))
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
        .padding(.horizontal, 20)
        .frame(height: layout.fieldHeight)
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
                                .padding(.horizontal, 20)
                                .padding(.top, 12)
                                .padding(.bottom, 4)
                        }
                        ResultRow(result: result, isSelected: index == model.selection, favicons: model.tabs.favicons)
                            .id(result.id)
                            .contentShape(Rectangle())
                            .onTapGesture { Task { await model.activate(result) } }
                            .onHover { if $0 { model.selection = index } }
                    }
                }
                .padding(.vertical, 8)
            }
            .frame(maxHeight: listMaxHeight)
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
    let favicons: FaviconCache

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 18)
            // One line per row: the URL / space name stays on the data (matching,
            // tests) but is not drawn.
            Text(result.title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            if result.group == .commands, !result.subtitle.isEmpty {
                Text(result.subtitle).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if isSelected, case .switchToTab = result.kind {
                Text("Switch to Tab").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        // The selection follows the pointer, so it is the row's hover: the active
        // space's accent, with the shared row radius and timing.
        .background(RoundedRectangle.continuous(CornerRadius.row)
            .fill(isSelected ? Color(nsColor: Palette.accent).opacity(0.22) : .clear))
        .animation(Interaction.animation, value: isSelected)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    /// Pages show their site's favicon (like the sidebar); everything else its symbol.
    @ViewBuilder private var icon: some View {
        if let page = result.pageURL, let image = favicons.image(for: result.faviconURL, page: page) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle.continuous(CornerRadius.image))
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
