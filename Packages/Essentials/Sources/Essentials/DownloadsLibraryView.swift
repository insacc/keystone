import DesignSystem
import SwiftUI

enum DownloadsLibraryText {
    static let title = "Downloads"
    static let more = "Download Options"
    static let clearFinished = "Clear Finished"
    static let openFolder = "Open Downloads Folder"
    static let emptyTitle = "No Downloads"
    static let emptyDetail = "Files you download appear here until you quit Keystone."
}

/// The Library's Downloads: this session's downloads with live progress.
struct DownloadsLibraryView: View {
    let model: DownloadsModel

    var body: some View {
        LibraryPane(title: DownloadsLibraryText.title) {
            LibraryMenu(label: DownloadsLibraryText.more) {
                Button(DownloadsLibraryText.clearFinished) { model.clearFinished() }
                    .disabled(model.records.allSatisfy(\.isActive))
                Button(DownloadsLibraryText.openFolder) { model.openFolder() }
            }
        } content: {
            if model.records.isEmpty {
                LibraryEmptyState(icon: "arrow.down.circle", title: DownloadsLibraryText.emptyTitle,
                                  detail: DownloadsLibraryText.emptyDetail)
            } else {
                ForEach(model.records) { record in
                    DownloadRow(record: record, model: model)
                        .chromeHover(cornerRadius: Interaction.rowCornerRadius)
                }
            }
        }
    }
}
