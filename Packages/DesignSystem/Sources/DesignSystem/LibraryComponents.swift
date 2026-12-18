import AppKit
import SwiftUI

/// The frame of a Library section: title and actions in the window's top row,
/// an optional search field, then a lazy list.
public struct LibraryPane<Actions: View, Content: View>: View {
    let title: String
    let searchPrompt: String
    let query: Binding<String>?
    let actions: Actions
    let content: Content

    /// Pass `query` to show the search field.
    public init(title: String, searchPrompt: String = "", query: Binding<String>? = nil,
                @ViewBuilder actions: () -> Actions, @ViewBuilder content: () -> Content) {
        self.title = title
        self.searchPrompt = searchPrompt
        self.query = query
        self.actions = actions()
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                // Not hit-testable, so the window drag area behind it gets the mouse.
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                actions.foregroundStyle(.secondary)
            }
            .frame(height: 28)
            .padding(.horizontal, 14)
            if let query { searchField(query) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) { content }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .background(OverlayScrollers())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func searchField(_ query: Binding<String>) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(searchPrompt, text: query)
                .textFieldStyle(.plain)
                .accessibilityLabel(searchPrompt)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: Interaction.rowCornerRadius).fill(Color.primary.opacity(0.07)))
        .padding(.horizontal, 10)
    }
}

/// One entry of a Library list: icon, title, caption, and a control shown on hover.
public struct LibraryRow<Icon: View, Accessory: View>: View {
    let title: String
    let subtitle: String
    let isActive: Bool
    let action: () -> Void
    let icon: Icon
    let accessory: Accessory
    @State private var hovered = false

    public init(title: String, subtitle: String, isActive: Bool = false, action: @escaping () -> Void,
                @ViewBuilder icon: () -> Icon, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.subtitle = subtitle
        self.isActive = isActive
        self.action = action
        self.icon = icon()
        self.accessory = accessory()
    }

    public var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory
                .foregroundStyle(.secondary)
                .opacity(hovered ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .chromeHover(isActive: isActive, cornerRadius: Interaction.rowCornerRadius)
        .onHover { hovered = $0 }
        .onTapGesture(perform: action)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(subtitle)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { action() }
        // VoiceOver has no hover: it gets the accessory's buttons as row actions.
        .accessibilityActions { accessory }
    }
}

public extension LibraryRow where Accessory == EmptyView {
    init(title: String, subtitle: String, isActive: Bool = false, action: @escaping () -> Void,
         @ViewBuilder icon: () -> Icon) {
        self.init(title: title, subtitle: subtitle, isActive: isActive, action: action, icon: icon,
                  accessory: { EmptyView() })
    }
}

/// A heading between Library rows.
public struct LibraryGroupHeader: View {
    let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// What a Library section shows when it has nothing to list.
public struct LibraryEmptyState: View {
    let icon: String
    let title: String
    let detail: String

    public init(icon: String, title: String, detail: String) {
        self.icon = icon
        self.title = title
        self.detail = detail
    }

    public var body: some View {
        ContentUnavailableView(title, systemImage: icon, description: Text(detail))
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
    }
}

/// The ellipsis menu in a Library section's top row.
public struct LibraryMenu<Content: View>: View {
    let label: String
    let content: Content

    public init(label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    public var body: some View {
        Menu { content } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: ChromeIconButton.defaultSize.width, height: ChromeIconButton.defaultSize.height)
            .chromeHover()
            .help(label)
            .accessibilityLabel(label)
    }
}

/// Keeps the enclosing scroll view on overlay scrollers whatever the system
/// setting: a legacy scroller draws an opaque track over the themed sidebar and
/// takes width from the rows.
private struct OverlayScrollers: NSViewRepresentable {
    func makeNSView(context: Context) -> OverlayScrollerView { OverlayScrollerView() }
    func updateNSView(_ view: OverlayScrollerView, context: Context) { view.apply() }
}

@MainActor
final class OverlayScrollerView: NSView {
    private var observation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observation = nil
        guard window != nil, let scroll = enclosingScrollView else { return }
        apply()
        // AppKit and SwiftUI reset the style, e.g. when a mouse is plugged in.
        observation = scroll.observe(\.scrollerStyle) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func apply() {
        guard let scroll = enclosingScrollView, scroll.scrollerStyle != .overlay else { return }
        scroll.scrollerStyle = .overlay
    }
}
