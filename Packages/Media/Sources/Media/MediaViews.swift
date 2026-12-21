import AppKit
import BrowserCore
import DesignSystem
import SwiftUI

/// The small card at the bottom of the sidebar while any tab, in any space, has media.
struct MediaCard: View {
    let media: MediaCenter
    /// Exits picture-in-picture, stops the media and hides it from the card.
    let onClose: (SidebarItemID) -> Void

    @State private var isHovered = false

    private static let closeBadgeSize: CGFloat = 16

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
                // Shrinks to nothing before the controls give up any width.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { Task { await media.goTo(entry.id) } }
                .help("Go to tab")
                HStack(spacing: 2) {
                    control(entry.isPlaying ? "pause.fill" : "play.fill", entry.isPlaying ? "Pause" : "Play") {
                        Task { await media.togglePlay(entry.id) }
                    }
                    control(entry.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", entry.isMuted ? "Unmute" : "Mute") {
                        media.toggleMute(entry.id)
                    }
                    control("arrow.up.forward.square", "Go to Tab") { Task { await media.goTo(entry.id) } }
                }
                .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle.continuous(CornerRadius.row).fill(Color.primary.opacity(0.06)))
            .overlay(alignment: .topTrailing) {
                closeBadge(entry)
                    .offset(x: Self.closeBadgeSize / 2 - 2, y: -(Self.closeBadgeSize / 2 - 2))
            }
            // Room for the badge's overhang, so the hosting view neither clips nor stops hit-testing it.
            .padding(.horizontal, 8)
            .padding(.top, Self.closeBadgeSize / 2)
            .padding(.bottom, 4)
            // Hover covers the overhanging badge too, so moving onto it doesn't hide it.
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onDisappear { isHovered = false }
            .contextMenu {
                Button("Stop and Dismiss") { onClose(entry.id) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Now playing: \(entry.displayTitle)")
            .accessibilityAction(named: Text("Close")) { onClose(entry.id) }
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

    /// A round × on the card's top-right corner, shown only while the pointer is over the card.
    private func closeBadge(_ entry: MediaEntry) -> some View {
        Button { onClose(entry.id) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: Self.closeBadgeSize, height: Self.closeBadgeSize)
                .background(Circle().fill(.background))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.15), radius: 1.5, y: 0.5)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Close")
        .accessibilityLabel("Close")
        .opacity(isHovered ? 1 : 0)
        .allowsHitTesting(isHovered)
        .accessibilityHidden(!isHovered)
        .animation(Interaction.animation, value: isHovered)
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
