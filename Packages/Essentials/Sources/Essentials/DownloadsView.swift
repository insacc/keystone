import AppKit
import SwiftUI

/// The sidebar's bottom-bar downloads button: a progress ring while downloads
/// run, and a popover with the list.
struct DownloadsButton: View {
    let model: DownloadsModel
    @State private var showing = false

    var body: some View {
        if !model.records.isEmpty {
            Button { showing.toggle() } label: {
                ZStack {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                    if let fraction = model.overallFraction {
                        Circle().stroke(.quaternary, lineWidth: 2)
                        Circle().trim(from: 0, to: fraction)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    } else {
                        Circle().stroke(model.active.isEmpty ? Color.secondary.opacity(0.4) : .accentColor, lineWidth: 1.5)
                    }
                }
                .frame(width: 18, height: 18)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Downloads")
            .accessibilityLabel("Downloads")
            .popover(isPresented: $showing, arrowEdge: .top) { DownloadsList(model: model) }
        }
    }
}

struct DownloadsList: View {
    let model: DownloadsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Downloads").font(.headline)
                Spacer()
                Button("Clear") { model.clearFinished() }
                    .disabled(model.records.allSatisfy(\.isActive))
            }
            .padding(12)
            Divider()
            if model.records.isEmpty {
                Text("No downloads").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.records) { record in
                            DownloadRow(record: record, model: model)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .frame(width: 340)
    }
}

private struct DownloadRow: View {
    let record: DownloadRecord
    let model: DownloadsModel

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.fileName).lineLimit(1).truncationMode(.middle)
                if record.isActive {
                    if let fraction = record.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                Text(DownloadsModel.describe(record)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            actions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.open(record) }
        .contextMenu {
            Button("Open") { model.open(record) }.disabled(record.status != .complete)
            Button("Show in Finder") { model.showInFinder(record) }
            if let url = record.sourceURL {
                Button("Copy Download Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        switch record.status {
        case .inProgress, .paused:
            Button { model.cancel(record) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .help("Cancel")
        case .canceled, .interrupted:
            Button { model.retry(record) } label: { Image(systemName: "arrow.clockwise.circle.fill") }
                .buttonStyle(.borderless)
                .help("Retry")
        case .complete:
            Button { model.showInFinder(record) } label: { Image(systemName: "magnifyingglass.circle.fill") }
                .buttonStyle(.borderless)
                .help("Show in Finder")
        }
    }

    private var icon: NSImage {
        if let file = record.destination, FileManager.default.fileExists(atPath: file.path) {
            return NSWorkspace.shared.icon(forFile: file.path)
        }
        return NSWorkspace.shared.icon(for: .data)
    }
}
