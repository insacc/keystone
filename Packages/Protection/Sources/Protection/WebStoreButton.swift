import AppShell
import SwiftUI

/// "Add to Keystone" in the URL bar on Chrome Web Store detail pages. The
/// store's own "Add to Chrome" button stays disabled: Keystone's tabs have no
/// chrome.webstorePrivate, so the store treats Keystone as another browser.
struct WebStoreButton: View {
    let controller: ExtensionsController
    let tabs: TabManager
    let openSettings: () -> Void
    @State private var failure: String?
    @State private var showingFailure = false

    var body: some View {
        if let url = tabs.activeTabState?.url,
           let id = ExtensionPackage.identifier(from: url.absoluteString) {
            content(id: id, url: url)
        }
    }

    @ViewBuilder
    private func content(id: String, url: URL) -> some View {
        if controller.isAdded(id) {
            Button(action: openSettings) {
                label("Added", systemImage: "checkmark")
            }
            .buttonStyle(.chrome)
            .layoutPriority(1)
            .help(controller.needsRestart
                  ? "Quit and reopen Keystone to start this extension."
                  : "This extension is installed. Click to manage extensions.")
            .accessibilityLabel("Extension added")
        } else {
            Button { add(url) } label: {
                if controller.isInstalling {
                    label("Adding…", systemImage: "arrow.down.circle")
                } else {
                    label("Add", systemImage: "puzzlepiece.extension")
                }
            }
            .buttonStyle(.chrome)
            .layoutPriority(1)
            .disabled(controller.isInstalling)
            .help("Install this extension in Keystone")
            .accessibilityLabel("Add extension to Keystone")
            .popover(isPresented: $showingFailure, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(failure ?? "")
                    Button("Open Extensions Settings") {
                        showingFailure = false
                        openSettings()
                    }
                }
                .padding(12)
                .frame(width: 260, alignment: .leading)
            }
        }
    }

    /// Laid out like the shield badge (icon and text in an HStack). The titles are
    /// short ("Add", "Adding…", "Added") so they fit the sidebar's URL bar at its
    /// default width. `fixedSize` and `layoutPriority` keep the title whole: the URL
    /// field next to it shrinks instead, so the title never turns into "Ad…".
    /// The tooltip and accessibility label carry the full "to Keystone" wording.
    private func label(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
            Text(title).lineLimit(1)
        }
        .font(.system(size: 10, weight: .semibold))
        .padding(.horizontal, 4)
        .frame(height: 22)
        .fixedSize()
    }

    private func add(_ url: URL) {
        Task {
            if await controller.add(url.absoluteString) { return }
            failure = controller.errorMessage ?? ExtensionError.downloadFailed.localizedDescription
            showingFailure = true
        }
    }
}
