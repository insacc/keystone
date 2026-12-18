import AppKit
import BrowserCore
import DesignSystem
import SwiftUI

/// The small card at the bottom of the sidebar while any tab, in any space, has media.
struct MediaCard: View {
    let media: MediaCenter
    /// Exits picture-in-picture, stops the media and hides it from the card.
    let onClose: (SidebarItemID) -> Void

    var body: some View {
        if let entry = media.current {
            HStack(spacing: 8) {
                icon(entry)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle.continuous(CornerRadius.image))
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.displayTitle).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if !entry.artist.isEmpty {
                        Text(entry.artist).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { Task { await media.goTo(entry.id) } }
                .help("Go to tab")
                control(entry.isPlaying ? "pause.fill" : "play.fill", entry.isPlaying ? "Pause" : "Play") {
                    Task { await media.togglePlay(entry.id) }
                }
                control(entry.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", entry.isMuted ? "Unmute" : "Mute") {
                    media.toggleMute(entry.id)
                }
                control("arrow.up.forward.square", "Go to Tab") { Task { await media.goTo(entry.id) } }
                control("xmark", "Close") { onClose(entry.id) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle.continuous(CornerRadius.row).fill(Color.primary.opacity(0.06)))
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
            .contextMenu {
                Button("Stop and Dismiss") { onClose(entry.id) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Now playing: \(entry.displayTitle)")
        }
    }

    @ViewBuilder private func icon(_ entry: MediaEntry) -> some View {
        if let data = entry.faviconData, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: entry.hasVideo ? "play.rectangle.fill" : "music.note")
                .foregroundStyle(.secondary)
        }
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        ChromeIconButton(symbol, label: label, size: CGSize(width: 20, height: 20), pointSize: 11, action: action)
    }
}

struct MediaSettingsView: View {
    let pip: AutoPictureInPicture
    let devToolbar: DevToolbarModel

    var body: some View {
        Form {
            Section("Picture in Picture") {
                Toggle("Pop out playing videos when I switch tabs or apps", isOn: Binding(
                    get: { pip.isEnabled }, set: { wanted in Task { await pip.setEnabled(wanted) } }))
                if !pip.exceptions.isEmpty {
                    ForEach(pip.exceptions.sorted(), id: \.self) { site in
                        HStack {
                            Text(site)
                            Spacer()
                            Button("Remove") { Task { await pip.setException(false, for: site) } }
                        }
                    }
                } else {
                    Text("Never on: none. Use \u{201C}Turn Off Auto Picture in Picture for This Site\u{201D} in the command bar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Developer") {
                Toggle("Show the developer toolbar on localhost and .local sites", isOn: Binding(
                    get: { devToolbar.isEnabled }, set: { wanted in Task { await devToolbar.setEnabled(wanted) } }))
            }
        }
        .formStyle(.grouped)
    }
}
