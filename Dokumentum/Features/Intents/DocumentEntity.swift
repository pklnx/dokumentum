import AppIntents
import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData

/// A document as Shortcuts sees it (pklnx/dokumentum-legacy#13, part 3; plan §6): a value built from the library's `LibraryDocument`, never a
/// model object. Its identifier is the `instanceID`, the app's handle of a document and the identifier of its Spotlight
/// item (T2), never `Document.id`, which copies can share until the dedupe of #32.
struct DocumentEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Document", comment: "Shortcuts: the type of a document."),
        numericFormat: LocalizedStringResource(
            "\(placeholder: .int) documents", comment: "Shortcuts: a number of documents."))

    static let defaultQuery = DocumentQuery()

    let id: UUID
    /// The display title: "Untitled document" for an empty one.
    @Property(title: LocalizedStringResource("Title", comment: "Shortcuts: a document's title."))
    var title: String
    @Property(title: LocalizedStringResource("Correspondent", comment: "Shortcuts: a document's correspondent."))
    var correspondent: String?
    @Property(title: LocalizedStringResource("Document Type", comment: "Shortcuts: a document's type."))
    var documentType: String?
    /// The display paths of the document's tags ("Tax › 2024"), sorted.
    @Property(title: LocalizedStringResource("Tags", comment: "Shortcuts: a document's tags."))
    var tags: [String]
    @Property(title: LocalizedStringResource("Date", comment: "Shortcuts: a document's date."))
    var documentDate: Date
    @Property(title: LocalizedStringResource("Added", comment: "Shortcuts: when a document was added to the archive."))
    var addedDate: Date
    @Property(title: LocalizedStringResource("Inbox", comment: "Shortcuts: whether a document is in the Inbox."))
    var isInbox: Bool

    init(
        id: UUID, title: String, correspondent: String?, documentType: String?, tags: [String], documentDate: Date,
        addedDate: Date, isInbox: Bool
    ) {
        self.id = id
        self.title = title
        self.correspondent = correspondent
        self.documentType = documentType
        self.tags = tags
        self.documentDate = documentDate
        self.addedDate = addedDate
        self.isInbox = isInbox
    }

    /// The display title; as the subtitle correspondent · date; the stored thumbnail as the image, read when the system
    /// asks for it.
    var displayRepresentation: DisplayRepresentation {
        let id = id
        return DisplayRepresentation(
            title: .verbatim(title), subtitle: .verbatim(subtitle), synonyms: [],
            image: {
                let services = await IntentServices.current
                guard let container = services?.container, let data = ThumbnailLoader.data(for: id, in: container)
                else { return nil }
                return DisplayRepresentation.Image(data: data)
            })
    }

    /// "Stadtwerke Musterstadt · 14 Nov 2026", or only the date without a correspondent.
    var subtitle: String {
        let date = documentDate.formatted(date: .abbreviated, time: .omitted)
        guard let correspondent, !correspondent.isEmpty else { return date }
        return "\(correspondent) · \(date)"
    }
}

/// The documents as the intents read them (pklnx/dokumentum-legacy#13, part 3): the library's light list query (`StoreLibrarySource.read`, no
/// text, no blob), in a fresh context off the main actor. Of copies sharing an `instanceID` the pick is kept (pklnx/dokumentum-legacy#344: the
/// copy modified last, then the smaller token), the one `StoreLibrarySource.read` collapses to for the list, the
/// Spotlight reader and the search; a document whose pick is trashed is trashed.
struct IntentLibrary: Sendable {
    /// One per `instanceID`, trashed ones included.
    let documents: [LibraryDocument]
    let tree: TagTree
    let unlistedTagNames: [UUID: String]
    /// "Untitled document" in the app's language.
    let untitled: String

    @concurrent
    static func read(_ services: IntentServices) async throws -> IntentLibrary {
        let context = ModelContext(services.container)
        context.autosaveEnabled = false
        let snapshot = try StoreLibrarySource.read(in: context)
        return IntentLibrary(
            documents: snapshot.documents, tree: TagTree(snapshot.tags),
            unlistedTagNames: snapshot.unlistedTagNames,
            untitled: String(localized: "Untitled document", comment: "A document's title when it has none."))
    }

    /// The documents that are not in the trash.
    var live: [LibraryDocument] { documents.filter { !$0.isTrashed } }

    func entity(_ document: LibraryDocument) -> DocumentEntity {
        let fields = SearchFields(document, tree: tree, unlistedTagNames: unlistedTagNames)
        return DocumentEntity(
            id: document.instanceID, title: displayTitle(document.title, fallback: untitled),
            correspondent: fields.correspondent.isEmpty ? nil : fields.correspondent,
            documentType: fields.documentType.isEmpty ? nil : fields.documentType,
            tags: fields.tagPaths.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            documentDate: document.documentDate, addedDate: document.createdAt, isInbox: document.isInbox)
    }
}
