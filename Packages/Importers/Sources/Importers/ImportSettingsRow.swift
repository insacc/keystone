import SwiftUI

/// Settings › General › Import: opens the import window.
struct ImportSettingsRow: View {
    let openImport: () -> Void

    var body: some View {
        HStack {
            Text("Bring your tabs, spaces and bookmarks from Arc, Zen or Chrome.")
            Spacer()
            Button("Import…", action: openImport)
        }
    }
}
