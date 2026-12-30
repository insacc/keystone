import AppKit
import SwiftUI

@MainActor
@Observable
final class PictureInPictureTitleModel {
    var title = ""
    var favicon: NSImage?
    @ObservationIgnored var open: () -> Void = {}
}

/// The video's name over the floating window's site label; clicking it goes back to the tab.
struct PictureInPictureTitleView: View {
    let model: PictureInPictureTitleModel

    var body: some View {
        Button {
            model.open()
        } label: {
            HStack(spacing: 6) {
                if let favicon = model.favicon {
                    Image(nsImage: favicon).resizable().scaledToFit().frame(width: 14, height: 14)
                }
                Text(model.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            // A fill too faint to see, so the whole title catches the pointer; the visible backing is
            // PictureInPictureTitleMask's band.
            .background(Color.black.opacity(0.01))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Back to tab")
        .accessibilityLabel("Back to tab: \(model.title)")
    }
}

/// Hosts the title in its panel. Keystone is usually in the background when the title is
/// clicked, so the click that activates the app must also press the button.
final class PictureInPictureTitleHostingView: NSHostingView<PictureInPictureTitleView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
