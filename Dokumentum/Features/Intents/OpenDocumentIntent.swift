import AppIntents
import Foundation

/// "Open Document" (pklnx/dokumentum-legacy#13, part 3; plan §4, §6): the app comes to the front and the library window that was active last
/// opens the document, through the same router as a tapped Spotlight result or reminder (`DocumentRouter`, reason
/// `.shortcut`): All Documents, or the Trash for a document trashed meanwhile; a gone one opens nothing (Q5).
struct OpenDocumentIntent: OpenIntent {
    static let title = LocalizedStringResource("Open Document", comment: "Shortcuts: the action that opens a document.")
    /// The app process only (T6).
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: LocalizedStringResource("Document", comment: "Shortcuts, Open Document: the document to open."))
    var target: DocumentEntity

    init() {}

    init(target: DocumentEntity) {
        self.target = target
    }

    func perform() async throws -> some IntentResult {
        let services = try IntentServices.require(await IntentServices.current)
        let id = target.id
        await services.router.open(id, for: .shortcut)
        return .result()
    }
}
