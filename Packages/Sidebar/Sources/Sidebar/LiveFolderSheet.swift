import BrowserCore
import Observation
import SwiftUI

/// The state of the "New Live Folder" sheet.
@MainActor
@Observable
final class LiveFolderSheetModel {
    var kind: LiveFolderSourceKind = .feed {
        didSet { if kind != oldValue { errorMessage = nil } }
    }
    var input = "" {
        // SwiftUI also writes an unchanged value back, which is not an edit.
        didSet { if input != oldValue { errorMessage = nil } }
    }
    private(set) var isCreating = false
    private(set) var errorMessage: String?

    @ObservationIgnored private let controller: LiveFolderController
    @ObservationIgnored private let space: SpaceID
    @ObservationIgnored private let close: () -> Void
    @ObservationIgnored private var creation: Task<Void, Never>?

    init(controller: LiveFolderController, space: SpaceID, close: @escaping () -> Void) {
        self.controller = controller
        self.space = space
        self.close = close
    }

    var canCreate: Bool {
        !isCreating && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The Create button.
    func submit() {
        guard canCreate else { return }
        creation = Task { await create() }
    }

    /// Creates the folder and closes the sheet, or shows why it could not.
    func create() async {
        guard canCreate else { return }
        isCreating = true
        defer { isCreating = false }
        errorMessage = nil
        do throws(LiveFolderError) {
            try await controller.create(try LiveFolderSource.parse(input, as: kind), in: space)
        } catch {
            errorMessage = error.message
            return
        }
        // Cancelled too late to stop the folder: the sheet is already closed.
        if !Task.isCancelled { close() }
    }

    /// Closes the sheet; a download still running creates nothing.
    func cancel() {
        creation?.cancel()
        close()
    }
}

/// Asks for a feed address or a GitHub repository.
struct LiveFolderSheet: View {
    @Bindable var model: LiveFolderSheetModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(LiveFolderText.sheetTitle).font(.headline)
            Picker(LiveFolderText.sourcePicker, selection: $model.kind) {
                ForEach(LiveFolderSourceKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(model.isCreating)
            TextField(model.kind.title, text: $model.input, prompt: Text(model.kind.placeholder))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .disabled(model.isCreating)
            if let errorMessage = model.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if model.isCreating { ProgressView().controlSize(.small) }
                Button(LiveFolderText.cancel, action: model.cancel).keyboardShortcut(.cancelAction)
                Button(LiveFolderText.create, action: model.submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canCreate)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
