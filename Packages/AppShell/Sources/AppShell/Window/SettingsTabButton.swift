import Observation
import SwiftUI

/// Which Settings pane is showing; the toolbar tabs draw their selected state from it.
@MainActor @Observable
final class SettingsTabSelection {
    var selectedID: String
    init(selectedID: String) { self.selectedID = selectedID }
}

/// One Settings toolbar tab. Every tab has the same size whatever its title;
/// long titles wrap to two lines.
struct SettingsTabButton: View {
    static let size = CGSize(width: 70, height: 54)

    let pane: SettingsPane
    let selection: SettingsTabSelection
    let action: () -> Void

    var body: some View {
        let isSelected = selection.selectedID == pane.id
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: pane.icon)
                    .font(.system(size: 17))
                    .frame(height: 22)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                Text(pane.title)
                    .font(.system(size: 11))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(.primary)
            }
            .padding(.top, 4)
            .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.primary.opacity(0.08) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
