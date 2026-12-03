import AppIntents
import Foundation

/// "Find Documents" (pklnx/dokumentum-legacy#13, part 3; plan §6; maintainer decision Q3): the library's search, in All Documents (no trash),
/// in list order. It finds by the notes and the archive serial number too (pklnx/dokumentum-legacy#14, parts 2 and 3), so its description
/// names them. It returns at most `IntentDialogText.findLimit` documents; the dialog counts every match and says
/// when only the first ones are returned (N6).
struct FindDocumentsIntent: AppIntent {
    static let title = LocalizedStringResource("Find Documents", comment: "Shortcuts: the action that searches.")
    static let description = IntentDescription(
        LocalizedStringResource(
            "Finds documents by words in their title, correspondent, document type, tags, notes or text, or by their archive serial number.",
            comment: "Shortcuts: what the Find Documents action does."))
    /// It runs without opening the app's window: the result is the documents.
    static let supportedModes: IntentModes = .background
    /// The app process only (T6).
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: LocalizedStringResource("Search Text", comment: "Shortcuts, Find Documents: the words to find."))
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Find documents with \(\.$text)")
    }

    init() {}

    init(text: String) {
        self.text = text
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[DocumentEntity]> & ProvidesDialog {
        let services = try IntentServices.require(await IntentServices.current)
        let found = try await DocumentQuery.find(text, in: services)
        return .result(value: found.entities, dialog: IntentDialog(.verbatim(IntentDialogText.found(found.total))))
    }
}
