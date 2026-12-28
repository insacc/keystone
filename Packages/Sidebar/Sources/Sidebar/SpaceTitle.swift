import AppKit
import AppShell
import BrowserCore
import SwiftUI

/// The current space's icon and name above its pinned tabs, like Arc.
struct SpaceTitle: View {
    let tabs: TabManager
    /// The window it sits in; nil follows the focused one.
    var session: WindowSession?
    private var windowSession: WindowSession { session ?? tabs.currentSession }

    var body: some View {
        if let space = windowSession.activeSpace {
            HStack(spacing: 8) {
                Self.icon(space.icon)
                    .frame(width: 16, height: 16)
                Text(space.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Space: \(space.name)")
            .accessibilityIdentifier("space-title")
        }
    }

    /// An emoji, an SF Symbol name, or a dot when the space has no icon.
    @ViewBuilder
    static func icon(_ icon: String?) -> some View {
        if let icon, !icon.isEmpty {
            if NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil {
                Image(systemName: icon).font(.system(size: 12, weight: .medium))
            } else {
                Text(icon).font(.system(size: 13))
            }
        } else {
            Circle().fill(.secondary).frame(width: 7, height: 7)
        }
    }
}
