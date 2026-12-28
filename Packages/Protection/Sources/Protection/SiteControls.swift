import AppShell
import DesignSystem
import EngineKit
import SwiftUI

/// Origin string the engine's PermissionStore uses ("https://host[:port]").
func permissionOrigin(of url: URL?) -> String? {
    guard let url, let scheme = url.scheme, let host = url.host() else { return nil }
    if let port = url.port, !(scheme == "https" && port == 443), !(scheme == "http" && port == 80) {
        return "\(scheme)://\(host):\(port)"
    }
    return "\(scheme)://\(host)"
}

/// The icon at the left of the URL bar: a lock (or warning) that opens site controls.
/// With no page open it is a slider icon that opens Settings.
struct SiteControlsButton: View {
    let protection: ProtectionController
    let tabs: TabManager
    let commands: CommandRegistry
    @State private var showing = false

    var body: some View {
        let url = tabs.activeTabState?.url
        let secure = url?.scheme == "https"
        let label = url == nil ? "Settings" : "Site controls"
        Button(action: activate) {
            Image(systemName: url == nil ? "slider.horizontal.3" : (secure ? "lock.fill" : "exclamationmark.triangle"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(secure || url == nil ? Color.secondary : Color.orange)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.chrome)
        .help(label)
        .accessibilityLabel(label)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            if let tab = tabs.activeTab {
                SiteControlsView(protection: protection, tabs: tabs, tab: tab, commands: commands)
            }
        }
    }

    /// Site controls need a page; without one the button opens Settings.
    private func activate() {
        if tabs.activeTabState?.url == nil {
            commands.perform("app.settings")
        } else {
            showing.toggle()
        }
    }
}

/// The shield at the right of the URL bar with the number of blocked requests.
struct ShieldBadge: View {
    let protection: ProtectionController
    let tabs: TabManager
    let commands: CommandRegistry
    @State private var showing = false

    var body: some View {
        let site = ContentBlocker.site(of: tabs.activeTabState?.url)
        let count = protection.blockedCount(for: tabs.activeTab)
        let active = site != nil && protection.isBlocking(site: site)
        if tabs.activeTab != nil, site != nil {
            Button { showing.toggle() } label: {
                HStack(spacing: 2) {
                    Image(systemName: active ? "shield.lefthalf.filled" : "shield.slash")
                    if active, count > 0 { Text(count > 999 ? "999+" : "\(count)").monospacedDigit() }
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 4)
                .frame(height: 22)
                // The count stays whole in a narrow sidebar; the address shrinks instead.
                .fixedSize()
            }
            .buttonStyle(.chrome)
            .help(active ? "\(count) ads and trackers blocked on this page" : "Ad blocking is off for this site")
            .accessibilityLabel(active ? "\(count) blocked" : "Ad blocking off")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                if let tab = tabs.activeTab {
                    SiteControlsView(protection: protection, tabs: tabs, tab: tab, commands: commands)
                }
            }
        }
    }
}

struct SiteControlsView: View {
    let protection: ProtectionController
    let tabs: TabManager
    let tab: any EngineTab
    let commands: CommandRegistry
    @State private var permissionsVersion = 0
    @State private var cleared: Int?

    /// Hit box of the zoom icon buttons; the percentage between them shares its height.
    private static let zoomButtonSize = CGSize(width: 22, height: 22)

    private var url: URL? { tab.state.url }
    private var site: String? { ContentBlocker.site(of: url) }
    private var origin: String? { permissionOrigin(of: url) }
    /// Reads `tabStates`, which is observed, so the label follows the zoom; `tab.state` is not.
    private var zoomPercentage: Int {
        let observed = tabs.tabStates.first { tabs.liveTab(for: $0.key) === tab }?.value
        return Int(((observed ?? tab.state).zoomFactor * 100).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            blockingSection
            if let origin { permissionsSection(origin) }
            zoomSection
            Divider()
            Button {
                Task { cleared = await protection.clearCookiesAndReload(tab) }
            } label: {
                Label(cleared.map { "Cleared \($0) cookie\($0 == 1 ? "" : "s")" } ?? "Clear Cookies and Reload",
                      systemImage: "trash")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 300)
    }

    private var header: some View {
        HStack(spacing: 8) {
            let secure = url?.scheme == "https"
            Image(systemName: secure ? "lock.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(secure ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(site ?? url?.absoluteString ?? "").font(.headline).lineLimit(1)
                Text(secure ? "Connection is secure" : "Connection is not secure")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var blockingSection: some View {
        if let site {
            let blocking = protection.isBlocking(site: site)
            Toggle(isOn: Binding(get: { blocking },
                                 set: { wanted in Task { await protection.setBlocking(wanted, for: site) } })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Block ads and trackers")
                    Text(blocking ? "\(protection.blockedCount(for: tab)) blocked on this page"
                         : (protection.isEnabled ? "Off for this site" : "Off everywhere (Settings)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .disabled(!protection.isEnabled)
        }
    }

    @ViewBuilder private func permissionsSection(_ origin: String) -> some View {
        let store = tab.profile.permissions
        let entries = store.decisions.filter { $0.key.origin == origin }.sorted { $0.key.kind.rawValue < $1.key.kind.rawValue }
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Permissions").font(.subheadline.weight(.semibold))
                ForEach(entries, id: \.key) { entry in
                    Picker(entry.key.kind.rawValue.capitalized, selection: Binding(
                        get: { permissionsVersion >= 0 ? store.decision(for: origin, kind: entry.key.kind) : nil },
                        set: { decision in
                            store.set(decision, for: origin, kind: entry.key.kind)
                            permissionsVersion += 1
                        })) {
                        Text("Allow").tag(PermissionDecision?.some(.allow))
                        Text("Block").tag(PermissionDecision?.some(.deny))
                        Text("Ask").tag(PermissionDecision?.none)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder private var zoomSection: some View {
        if commands.command("zoom.in") != nil {
            HStack {
                Text("Zoom")
                Spacer()
                HStack(spacing: 2) {
                    zoomButton("minus", label: "Zoom Out", command: "zoom.out")
                    Button { _ = commands.perform("zoom.reset") } label: {
                        Text("\(zoomPercentage)%")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .frame(minWidth: 52, minHeight: Self.zoomButtonSize.height)
                    }
                    .buttonStyle(.chrome)
                    .help("Actual Size")
                    zoomButton("plus", label: "Zoom In", command: "zoom.in")
                }
            }
        }
    }

    private func zoomButton(_ symbol: String, label: String, command: String) -> some View {
        ChromeIconButton(symbol, label: label, size: Self.zoomButtonSize, pointSize: 11) {
            _ = commands.perform(command)
        }
    }
}

struct ProtectionSettingsView: View {
    let protection: ProtectionController

    var body: some View {
        Form {
            Section("Content blocking") {
                Toggle("Block ads and trackers", isOn: Binding(
                    get: { protection.isEnabled },
                    set: { wanted in Task { await protection.setEnabled(wanted) } }))
                LabeledContent("Filter lists", value: "EasyList, EasyPrivacy")
                LabeledContent("Rules") { Text(protection.status.filterCount.formatted()) }
                LabeledContent("Updated") {
                    HStack {
                        Text(protection.status.updatedAt?.formatted(.relative(presentation: .named)) ?? "Never")
                        Button(protection.isUpdating ? "Updating…" : "Update Now") {
                            Task { await protection.updateNow() }
                        }
                        .disabled(protection.isUpdating)
                    }
                }
                if let error = protection.status.lastError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            Section("Sites where blocking is off") {
                if protection.allowlist.isEmpty {
                    Text("None. Turn blocking off for a site from the shield in the URL bar.")
                        .foregroundStyle(.secondary)
                }
                ForEach(protection.allowlist.sorted(), id: \.self) { site in
                    HStack {
                        Text(site)
                        Spacer()
                        Button("Remove") { Task { await protection.setBlocking(true, for: site) } }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
