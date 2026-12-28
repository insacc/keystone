import SwiftUI

/// A Settings card's header: an SF Symbol in a small tinted square, then the title.
struct SettingsSectionHeader: View {
    let title: String
    let icon: String?

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 22, height: 22)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityHidden(true)
            }
            Text(title).font(.headline)
        }
    }
}
