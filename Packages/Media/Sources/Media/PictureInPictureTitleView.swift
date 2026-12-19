import AppKit
import DesignSystem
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
        Button(action: model.open) {
            HStack(spacing: 6) {
                if let favicon = model.favicon {
                    Image(nsImage: favicon).resizable().scaledToFit().frame(width: 14, height: 14)
                }
                Text(model.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            // Opaque, so Chromium's own favicon and site name underneath never show through,
            // even after PictureInPictureTitleMask has faded out.
            .background(RoundedRectangle.continuous(CornerRadius.control).fill(Color.black))
            .contentShape(RoundedRectangle.continuous(CornerRadius.control))
        }
        .buttonStyle(.plain)
        .help("Back to tab")
        .accessibilityLabel("Back to tab: \(model.title)")
    }
}
