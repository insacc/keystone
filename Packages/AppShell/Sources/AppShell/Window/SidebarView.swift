import BrowserCore
import DesignSystem
import EngineKit
import SwiftUI

/// Temporary sidebar until Phase 5: address field, navigation buttons and a
/// plain tab list, plus whatever modules registered in SidebarSectionRegistry.
struct SidebarView: View {
    let tabs: TabManager
    @Bindable var address: AddressBarModel
    let sections: SidebarSectionRegistry
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            navigationBar
            addressField
            ForEach(sections.sections(in: .top)) { $0.makeView() }
            tabList
            ForEach(sections.sections(in: .bottom)) { $0.makeView() }
            bottomBar
        }
        .padding(.horizontal, 10)
        .padding(.top, 36)  // traffic lights
        .padding(.bottom, 10)
        .onChange(of: address.focusRequest) { addressFocused = true }
        .onChange(of: tabs.activeTab?.state.url) { if !addressFocused { syncAddress() } }
        .onChange(of: tabs.activeItemID) { syncAddress() }
    }

    private var navigationBar: some View {
        HStack(spacing: 4) {
            Spacer()
            iconButton("chevron.left", "Back", enabled: tabs.activeTab?.state.canGoBack == true) { tabs.activeTab?.goBack() }
            iconButton("chevron.right", "Forward", enabled: tabs.activeTab?.state.canGoForward == true) {
                tabs.activeTab?.goForward()
            }
            iconButton("arrow.clockwise", "Reload", enabled: tabs.activeTab != nil) { tabs.activeTab?.reload() }
        }
    }

    private var addressField: some View {
        TextField("Search or enter address", text: $address.text)
            .textFieldStyle(.roundedBorder)
            .focused($addressFocused)
            .accessibilityIdentifier("address-field")
            .onSubmit {
                let input = address.text
                let newTab = address.opensNewTab
                address.opensNewTab = false
                addressFocused = false
                Task { await tabs.navigate(input, newTab: newTab) }
            }
            .onExitCommand {
                addressFocused = false
                syncAddress()
            }
    }

    private var tabList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(tabs.contents.pinned) { node in row(node.item, depth: 0) }
                if !tabs.contents.pinned.isEmpty { Divider().padding(.vertical, 4) }
                Button {
                    address.focus(newTab: true)
                } label: {
                    Label("New Tab", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 5)
                        .padding(.horizontal, 6)
                }
                .buttonStyle(ChromeButtonStyle(cornerRadius: Interaction.rowCornerRadius))
                ForEach(tabs.contents.today) { node in row(node.item, depth: 0) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func row(_ item: SidebarItem, depth: Int) -> some View {
        let isActive = item.id == tabs.activeItemID
        let state = tabs.tabStates[item.id]
        return HStack(spacing: 6) {
            favicon(state)
            Text(state.map { $0.title.isEmpty ? item.displayTitle : $0.title } ?? item.displayTitle)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if state?.isAudible == true { Image(systemName: "speaker.wave.2.fill").font(.caption) }
            Button {
                Task { await tabs.close(item.id) }
            } label: {
                Image(systemName: "xmark").font(.caption2).frame(width: 18, height: 18)
            }
            .buttonStyle(.chrome)
            .opacity(isActive ? 1 : 0.4)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .chromeHover(isActive: isActive, cornerRadius: Interaction.rowCornerRadius)
        .onTapGesture { Task { await tabs.activate(item.id) } }
        .accessibilityIdentifier("tab-row")
    }

    @ViewBuilder
    private func favicon(_ state: TabState?) -> some View {
        if let image = state?.favicon {
            Image(nsImage: image).resizable().frame(width: 16, height: 16)
        } else {
            Image(systemName: "globe").frame(width: 16, height: 16).foregroundStyle(.secondary)
        }
    }

    private var bottomBar: some View {
        HStack {
            ForEach(sections.sections(in: .bottomBar)) { $0.makeView() }
            Spacer()
        }
    }

    private func iconButton(_ symbol: String, _ label: String, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        ChromeIconButton(symbol, label: label, action: action)
            .foregroundStyle(enabled ? .primary : .tertiary)
            .disabled(!enabled)
    }

    private func syncAddress() {
        address.text = tabs.activeTab?.state.url?.absoluteString ?? ""
    }
}
