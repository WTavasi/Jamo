import SwiftUI

/// Profile → Privacy (DESIGN.md §14.7): export my data. Deleting the account joins it later.
struct PrivacyView: View {
    @State private var model: DataExport

    init(session: AppSession) {
        _model = State(initialValue: DataExport(session: session))
    }

    var body: some View {
        List {
            Section {
                Picker("Format", selection: $model.format) {
                    Text("Spreadsheets (CSV)").tag(ExportFormat.csv)
                    Text("One file (JSON)").tag(ExportFormat.json)
                }
                .disabled(model.isBusy)
                .accessibilityIdentifier("export-format")
                Button { Task { await model.start() } } label: {
                    HStack {
                        Text("Export my data")
                        Spacer()
                        if model.isBusy { ProgressView() }
                    }
                }
                .disabled(model.isBusy)
                .accessibilityIdentifier("export-start")
                if let message = model.message { FormMessage(text: message) }
                if model.isSaved {
                    Label("Saved", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("export-saved")
                }
            } header: {
                Text("Your data")
            } footer: {
                Text("""
                A copy of your profile, devices, accounts, transactions and goals. You choose where to save it. \
                Once saved, Jamo no longer protects it, so keep it somewhere private.
                """)
            }
        }
        .navigationTitle(Text("Privacy"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $model.needsStepUp, onDismiss: { Task { await model.stepUpClosed() } }, content: {
            StepUpSheet(reason: "You're about to export everything Jamo holds about you.") { code in
                await model.confirmStepUp(code: code)
            }
        })
        .fileExporter(
            isPresented: $model.isSaving,
            document: model.document,
            contentTypes: model.document.map { [$0.contentType] } ?? [],
            defaultFilename: model.document?.name,
            onCompletion: { model.saveClosed($0) },
            onCancellation: { model.saveClosed(nil) }
        )
    }
}
