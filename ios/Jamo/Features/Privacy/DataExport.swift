import Observation
import SwiftUI
import UniformTypeIdentifiers

/// ADR-0032: an export in memory, written only by the system's save sheet where the user picks.
nonisolated struct ExportDocument: FileDocument, Equatable {
    enum Contents: Equatable {
        case file(Data)
        case folder([String: Data])
    }

    static let readableContentTypes: [UTType] = []
    static let writableContentTypes: [UTType] = [.json, .folder]

    let name: String
    let contents: Contents

    init(_ data: ExportedData, format: ExportFormat) throws {
        name = ExportFiles.baseName(data)
        contents = switch format {
        case .json: .file(try ExportFiles.json(data))
        case .csv: .folder(ExportFiles.csv(data))
        }
    }

    /// Exports are never read back.
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    var contentType: UTType {
        switch contents {
        case .file: .json
        case .folder: .folder
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        switch contents {
        case .file(let data): FileWrapper(regularFileWithContents: data)
        case .folder(let files): FileWrapper(directoryWithFileWrappers: files.mapValues { FileWrapper(regularFileWithContents: $0) })
        }
    }
}

/// "Export my data" (DESIGN.md §6.2). The server decides: when it asks for step-up, the screen
/// asks for an authenticator code and tries again once.
@MainActor
@Observable
final class DataExport {
    private(set) var isBusy = false
    private(set) var message: String?
    private(set) var isSaved = false
    /// Held only while the save sheet needs it; dropped once iOS reports it saved or cancelled.
    private(set) var document: ExportDocument?
    var isSaving = false
    var needsStepUp = false
    private var confirmed = false

    var format = ExportFormat.csv
    let session: AppSession

    init(session: AppSession) {
        self.session = session
    }

    func start() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        message = nil
        isSaved = false
        do {
            let data = try await session.withSession { api, token throws(GatewayError) in try await api.exportData(token: token) }
            // Locked or signed out while waiting: keep nothing (ADR-0031).
            guard session.phase == .unlocked else { return }
            document = try ExportDocument(data, format: format)
            isSaving = true
        } catch GatewayError.server("step_up_required") {
            needsStepUp = true
        } catch GatewayError.server("rate_limited") {
            message = String(localized: "You can export your data 3 times a day. Try again tomorrow.")
        } catch {
            message = AuthMessages.text(for: error as? GatewayError ?? .unexpected, in: .general)
        }
    }

    /// Called by the step-up sheet. Returns a message for the sheet, or nil once confirmed.
    func confirmStepUp(code: String) async -> String? {
        do {
            try await session.stepUp(code: code)
        } catch {
            return AuthMessages.text(for: error, in: .authenticatorCode)
        }
        confirmed = true
        return nil
    }

    /// Runs the export only after the step-up sheet has gone, so the save sheet can appear.
    func stepUpClosed() async {
        guard confirmed else { return }
        confirmed = false
        await start()
    }

    /// nil means cancelled.
    func saveClosed(_ result: Result<URL, any Error>?) {
        document = nil
        isSaving = false
        switch result {
        case .success: isSaved = true
        case .failure: message = String(localized: "The file couldn't be saved. Try again.")
        case nil: break
        }
    }
}
