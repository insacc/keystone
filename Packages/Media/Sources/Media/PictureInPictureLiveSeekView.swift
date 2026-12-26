import AppKit
import SwiftUI

@MainActor
@Observable
final class PictureInPictureSeekButtonModel {
    let isForward: Bool
    @ObservationIgnored var action: () -> Void = {}

    init(isForward: Bool) {
        self.isForward = isForward
    }
}

/// One of the 10-second seek buttons Keystone adds to the floating window for live video.
struct PictureInPictureSeekButtonView: View {
    let model: PictureInPictureSeekButtonModel

    var body: some View {
        let symbol = model.isForward ? "goforward.10" : "gobackward.10"
        let label = model.isForward ? "Forward 10 seconds" : "Back 10 seconds"
        Button(action: model.action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // A fill too faint to see, so the window server sends clicks anywhere in the square
                // to this panel rather than through its transparent pixels to the video.
                .background(Color.black.opacity(0.01))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Hosts a seek button in its panel. Keystone is usually in the background when the floating
/// window is used, so the click that reaches the non-activating panel must also press the button.
final class PictureInPictureSeekButtonHostingView: NSHostingView<PictureInPictureSeekButtonView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
