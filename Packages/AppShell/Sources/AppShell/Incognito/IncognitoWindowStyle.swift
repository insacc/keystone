import AppKit
import DesignSystem
import SwiftUI

extension MainWindowController {
    /// Dark whatever the theme, never reopened by macOS, and saying what incognito means
    /// while no page is open.
    func applyIncognitoStyle() {
        window?.title = IncognitoText.windowTitle
        window?.isRestorable = false
        for view in root.sidebarContainer.subviews + root.page.subviews {
            (view as? ThemedBackgroundView)?.fixedPalette = .incognito
        }
        let notice = NSHostingView(rootView: IncognitoNoticeView())
        notice.sizingOptions = []  // the page card alone sets its size
        root.page.emptyView = notice
    }
}

/// What the page card shows while an incognito window has no tab.
struct IncognitoNoticeView: View {
    static let maximumTextWidth: CGFloat = 420

    var body: some View {
        IncognitoNoticeText()
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: Palette.contentBackground))
    }
}

struct IncognitoNoticeText: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: IncognitoText.symbol)
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(IncognitoText.noticeTitle)
                .font(.system(size: 18, weight: .semibold))
            Text(IncognitoText.noticeBody)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: IncognitoNoticeView.maximumTextWidth)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("incognito-notice")
    }
}
