import AppIntents
import DokumentumCore
import DokumentumKit
import Foundation
import UniformTypeIdentifiers

/// "Add File" (pklnx/dokumentum-legacy#13, part 3; plan §6; maintainer decision Q3): a PDF or an image becomes an Inbox document, through the
/// app's one importer, as a picked file does (`source: .file`). Processing starts by itself (the scheduler runs on
/// inserts). No tags, correspondent or type: the matching rules and the suggestions fill them, as for every import.
/// - With a title, and only for a **new** document, the title is set in a second save, after the import's commit. A
///   duplicate keeps its title.
/// - A duplicate of a document that is not in the trash returns that document; one of a trashed document returns none,
///   and the dialog says it is in the Trash (N6). A document that has left the Trash (pklnx/dokumentum-legacy#16, part 1a, Q8) is no
///   duplicate: the file imports as a new document, with the "Added" dialog.
/// - A failure throws the import's own message (`ImportNoticeStrings.app`).
struct AddFileIntent: AppIntent {
    static let title = LocalizedStringResource("Add File", comment: "Shortcuts: the action that adds a file.")
    static let description = IntentDescription(
        LocalizedStringResource(
            "Adds a PDF or an image to the Inbox.", comment: "Shortcuts: what the Add File action does."))
    /// It runs without opening the app's window: the result is the document.
    static let supportedModes: IntentModes = .background
    /// The app process only (T6).
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(
        title: LocalizedStringResource("File", comment: "Shortcuts, Add File: the file to add."),
        supportedContentTypes: [.pdf, .image])
    var file: IntentFile

    @Parameter(title: LocalizedStringResource("Title", comment: "Shortcuts, Add File: the new document's title."))
    var title: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$file) to Dokumentum") {
            \.$title
        }
    }

    init() {}

    init(file: IntentFile, title: String? = nil) {
        self.file = file
        self.title = title
    }

    func perform() async throws -> some IntentResult & ReturnsValue<DocumentEntity?> & ProvidesDialog {
        let services = try IntentServices.require(await IntentServices.current)
        let file = file
        let outcome = await services.importer.importFile(
            data: file.data, fileName: file.filename, contentType: file.type, source: .file)
        switch outcome {
        case .imported(let id):
            if let title, !normalizedTitle(title).isEmpty {
                await Self.applyTitle(title, to: id, in: services)
            }
            let entity = try await DocumentQuery.entity(id, in: services)
            let dialog = IntentDialogText.addFile(.added(title: entity?.title ?? ""))
            return .result(value: entity, dialog: IntentDialog(.verbatim(dialog)))
        case .duplicate(let id, let existing, false):
            let entity = try await DocumentQuery.entity(id, in: services)
            return .result(
                value: entity, dialog: IntentDialog(.verbatim(IntentDialogText.addFile(.duplicate(title: existing)))))
        case .duplicate(_, let existing, true):
            return .result(
                value: DocumentEntity?.none,
                dialog: IntentDialog(.verbatim(IntentDialogText.addFile(.duplicateInTrash(title: existing)))))
        case .failed(let failure):
            throw AddFileError(message: ImportNoticeStrings.app.failureLine(file.filename, failure))
        }
    }

    /// The given title on the new document, through `DocumentEditor` in the main context, as an edit in the info panel.
    /// A failed save is logged; the document stays with its file's name.
    @MainActor
    private static func applyTitle(_ title: String, to id: UUID, in services: IntentServices) {
        do {
            try DocumentEditor(context: services.container.mainContext).apply(.title(title), to: id)
        } catch {
            Log.importing.error("Shortcut title not saved: \(Log.code(of: error), privacy: .public)")
        }
    }
}

/// Add File could not import the file: the message of the import's notice for it (`ImportNoticeStrings.app`).
struct AddFileError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    let message: String

    var localizedStringResource: LocalizedStringResource { .verbatim(message) }
}

extension DocumentQuery {
    /// The entity of one live document; `nil` when it is gone or in the trash.
    static func entity(_ id: UUID, in services: IntentServices) async throws -> DocumentEntity? {
        let library = try await IntentLibrary.read(services)
        return library.live.first { $0.instanceID == id }.map(library.entity)
    }
}
