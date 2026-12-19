import AppShell
import DesignSystem
import SwiftUI

/// Brief, non-interactive messages over the page's top-right corner
/// ("Copied", "125%"). One at a time; a new one replaces the old.
@MainActor
final class Toaster {
    static let overlayID = "essentials.toast"

    private weak var overlays: OverlayHost?
    private var hideTask: Task<Void, Never>?
    /// Last text shown, for tests.
    private(set) var lastText: String?

    init(overlays: OverlayHost) {
        self.overlays = overlays
    }

    func show(_ text: String, icon: String? = nil, duration: Duration = .milliseconds(1200)) {
        lastText = text
        guard let overlays else { return }
        let size = CGSize(width: max(90, CGFloat(text.count) * 8 + (icon == nil ? 36 : 60)), height: 34)
        overlays.show(Self.overlayID, at: .pageTopTrailing(size: size, inset: 12),
                      options: .init(takesFocus: false, dismissOnOutsideClick: false,
                                     cornerRadius: CornerRadius.capsule(height: size.height))) {
            ToastView(text: text, icon: icon)
        }
        hideTask?.cancel()
        hideTask = Task { [weak overlays] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            overlays?.hide(Self.overlayID)
        }
    }
}

private struct ToastView: View {
    let text: String
    let icon: String?

    var body: some View {
        HStack(spacing: 6) {
            if let icon { Image(systemName: icon) }
            Text(text).font(.callout.weight(.medium)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .accessibilityElement(children: .combine)
    }
}
