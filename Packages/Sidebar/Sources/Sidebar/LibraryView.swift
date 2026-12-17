import AppKit
import AppShell
import DesignSystem
import SwiftUI

enum LibraryText {
    static let close = "Close Library"
}

/// The sidebar's browse mode, like Arc's Library: a rail of labelled sections,
/// and the selected one beside it. The themed sidebar surface is its background.
struct LibraryView: View {
    let library: LibraryRegistry

    /// Height of the top strip: the window buttons' row, which drags the window.
    private static let topStripHeight: CGFloat = 44

    private var selectedSection: LibrarySection? {
        library.sections.first { $0.id == library.selectedID }
    }

    var body: some View {
        HStack(spacing: 0) {
            rail
            if let selectedSection {
                // A new identity per section, so each one loads fresh.
                selectedSection.makeView().id(selectedSection.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .top) { WindowDragArea().frame(height: Self.topStripHeight) }
        .onExitCommand { library.close() }
    }

    private var rail: some View {
        VStack(spacing: 4) {
            ForEach(library.sections) { railItem($0) }
            Spacer(minLength: 0)
            ChromeIconButton("chevron.left", label: LibraryText.close) { library.close() }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, Self.topStripHeight)
        .padding(.bottom, 11)  // level with the bottom bar's Library button
        .padding(.horizontal, 10)
        .frame(width: Metrics.libraryRailWidth)
    }

    private func railItem(_ section: LibrarySection) -> some View {
        let isSelected = section.id == library.selectedID
        return Button { library.show(section.id) } label: {
            VStack(spacing: 4) {
                Image(systemName: section.icon)
                    .font(.system(size: 17))
                    .frame(height: 20)
                Text(section.title)
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .foregroundStyle(isSelected ? .primary : .secondary)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ChromeButtonStyle(isActive: isSelected, cornerRadius: Interaction.rowCornerRadius))
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Hosts the Library in the sidebar.
@MainActor
final class LibraryHostingView: NSHostingView<LibraryView> {
    /// Escape from the search field arrives here; SwiftUI's `onExitCommand` only
    /// covers focus it manages itself.
    override func cancelOperation(_ sender: Any?) {
        rootView.library.close()
    }
}
