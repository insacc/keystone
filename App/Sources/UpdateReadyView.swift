import DesignSystem
import SwiftUI

/// Sidebar row shown once an update is downloaded and ready: restarting installs it.
struct UpdateReadyView: View {
    let restart: @MainActor () -> Void

    var body: some View {
        Button(action: restart) {
            Label("Restart to Update", systemImage: "arrow.down.circle")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
                .padding(.horizontal, 6)
        }
        .buttonStyle(ChromeButtonStyle(cornerRadius: Interaction.rowCornerRadius))
        .help("A new version of Keystone is ready. Restart to install it; your tabs reopen.")
    }
}
