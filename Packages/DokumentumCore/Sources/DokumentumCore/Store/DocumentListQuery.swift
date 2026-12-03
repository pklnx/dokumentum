import DokumentumKit
import Foundation
import SwiftData

/// A correspondent, document type or tag as a list row shows it.
public struct MetadataReference: Hashable, Sendable {
    public var instanceID: UUID
    public var name: String

    public init(instanceID: UUID, name: String) {
        self.instanceID = instanceID
        self.name = name
    }
}

/// One row of a document list: a value without the extracted text and without the PDF or the thumbnail,
/// so code that shows a list cannot reach them without a separate fetch. Rows are keyed by `instanceID`:
/// `id` can repeat until the dedupe of #32. A list that shows documents holds one row per `instanceID`, the pick
/// (`DocumentCopies.collapse`, pklnx/dokumentum-legacy#344).
public struct DocumentSummary: Hashable, Sendable, Identifiable {
    public var instanceID: UUID
    public var documentID: UUID
    public var title: String
    public var createdAt: Date
    public var modifiedAt: Date
    /// The copy-order token (pklnx/dokumentum-legacy#335, V5), which the pick reads after `modifiedAt` (`DocumentCopies.collapse`). **No default
    /// value**, as in `RowState`: a row built field by field fails to compile instead of reading `nil`.
    public var tiebreaker: UUID?
    public var documentDate: Date
    public var isInbox: Bool
    /// Set while the document is in the trash.
    public var deletedAt: Date?
    public var pageCount: Int
    public var fileSize: Int
    public var originalFileName: String
    public var source: DocumentSource
    public var processingState: ProcessingState
    public var correspondent: MetadataReference?
    public var documentType: MetadataReference?
    /// The `instanceID`s of the document's tags.
    public var tagInstanceIDs: Set<UUID>
    /// The deadline (pklnx/dokumentum-legacy#12), by the read rule (`Document.deadline`); `nil` for none.
    public var deadline: DocumentDeadline?
    /// The day up to which due-date suggestions are dismissed (`Document.dismissedSuggestionDay`).
    public var dismissedSuggestionDay: DeadlineDay?
    /// The notes as stored (pklnx/dokumentum-legacy#14, part 2; `Document.notes`), `""` for none.
    public var notes: String
    /// A favorite (pklnx/dokumentum-legacy#14, part 3; `Document.isFavorite`).
    public var isFavorite: Bool
    /// The archive serial number by the read rule (pklnx/dokumentum-legacy#14, part 3; `Document.serialNumber`); `nil` for none.
    public var serialNumber: SerialNumber?

    public var id: UUID { instanceID }

    public init(
        instanceID: UUID,
        documentID: UUID,
        title: String,
        createdAt: Date,
        modifiedAt: Date,
        tiebreaker: UUID?,
        documentDate: Date,
        isInbox: Bool,
        deletedAt: Date?,
        pageCount: Int,
        fileSize: Int,
        originalFileName: String,
        source: DocumentSource,
        processingState: ProcessingState,
        correspondent: MetadataReference?,
        documentType: MetadataReference?,
        tagInstanceIDs: Set<UUID>,
        deadline: DocumentDeadline? = nil,
        dismissedSuggestionDay: DeadlineDay? = nil,
        notes: String = "",
        isFavorite: Bool = false,
        serialNumber: SerialNumber? = nil
    ) {
        self.instanceID = instanceID
        self.documentID = documentID
        self.title = title
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.tiebreaker = tiebreaker
        self.documentDate = documentDate
        self.isInbox = isInbox
        self.deletedAt = deletedAt
        self.pageCount = pageCount
        self.fileSize = fileSize
        self.originalFileName = originalFileName
        self.source = source
        self.processingState = processingState
        self.correspondent = correspondent
        self.documentType = documentType
        self.tagInstanceIDs = tagInstanceIDs
        self.deadline = deadline
        self.dismissedSuggestionDay = dismissedSuggestionDay
        self.notes = notes
        self.isFavorite = isFavorite
        self.serialNumber = serialNumber
    }

    /// The list order: newest `documentDate` first, then newest `createdAt`, then the smaller
    /// `instanceID`, so the order is the same on every run and device. Of copies sharing an `instanceID`, the order is
    /// that of the pick's row (`DocumentCopies.collapse` keeps only that row), so a document stands where its pick's
    /// dates put it.
    public static func listOrder(_ lhs: DocumentSummary, _ rhs: DocumentSummary) -> Bool {
        if lhs.documentDate != rhs.documentDate { return lhs.documentDate > rhs.documentDate }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.instanceID.uuidString < rhs.instanceID.uuidString
    }
}

/// The only list fetch of documents (plan.md, section 3.2, and pklnx/dokumentum-legacy#2's DW4): it reads the document rows and the
/// names of correspondent, type and tags, never the text, the PDF or the thumbnail. That holds because of the
/// model's shape: `Document` holds no large field, and the text, the PDF and the thumbnail are records of
/// their own that are never prefetched. `DocumentListQuerySQLTests` checks the SQL.
public enum DocumentListQuery {
    /// Which documents a list shows.
    public enum Filter: Hashable, Sendable {
        /// Not trashed and in the inbox.
        case inbox
        /// Not trashed.
        case all
        /// Trashed only.
        case trash
    }

    /// The scalars a row shows. **SwiftData on 27 ignores `propertiesToFetch`** and selects every column of
    /// `Document` (measured on pklnx/dokumentum-legacy#29); it stays as documentation of what a row reads, and nothing relies on it.
    public nonisolated(unsafe) static let fetchedProperties: [PartialKeyPath<Document>] = [
        \.id, \.instanceID, \.title, \.createdAt, \.modifiedAt, \.tiebreaker, \.documentDate, \.isInbox,
        \.deletedAt, \.pageCount, \.fileSize, \.originalFileName, \.sourceRaw, \.processingStateRaw, \.deadlineDay,
        \.deadlineLabel,
        \.deadlineSetAt, \.deadlineDoneAt, \.deadlineDismissedDay, \.notes, \.isFavorite, \.archiveSerialNumber,
    ]

    /// The relationships a row shows. Never `file`, `thumbnail` or `text`.
    public nonisolated(unsafe) static let prefetchedRelationships: [PartialKeyPath<Document>] = [
        \.correspondent, \.documentType, \.tags,
    ]

    /// The descriptor of the list fetch for `filter`.
    public static func descriptor(_ filter: Filter) -> FetchDescriptor<Document> {
        var descriptor = FetchDescriptor<Document>(
            predicate: predicate(filter),
            sortBy: [SortDescriptor(\.documentDate, order: .reverse), SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.propertiesToFetch = fetchedProperties
        descriptor.relationshipKeyPathsForPrefetching = prefetchedRelationships
        return descriptor
    }

    /// The rows for `filter`, in `DocumentSummary.listOrder`.
    public static func fetch(_ filter: Filter, in context: ModelContext) throws -> [DocumentSummary] {
        try context.fetch(descriptor(filter)).map(summary(of:)).sorted(by: DocumentSummary.listOrder)
    }

    static func predicate(_ filter: Filter) -> Predicate<Document> {
        switch filter {
        case .inbox:
            return #Predicate<Document> { $0.deletedAt == nil && $0.isInbox }
        case .all:
            return #Predicate<Document> { $0.deletedAt == nil }
        case .trash:
            return #Predicate<Document> { $0.deletedAt != nil }
        }
    }

    /// Reads only `fetchedProperties` and `prefetchedRelationships`.
    static func summary(of document: Document) -> DocumentSummary {
        DocumentSummary(
            instanceID: document.instanceID,
            documentID: document.id,
            title: document.title,
            createdAt: document.createdAt,
            modifiedAt: document.modifiedAt,
            tiebreaker: document.tiebreaker,
            documentDate: document.documentDate,
            isInbox: document.isInbox,
            deletedAt: document.deletedAt,
            pageCount: document.pageCount,
            fileSize: document.fileSize,
            originalFileName: document.originalFileName,
            source: document.source,
            processingState: document.processingState,
            correspondent: document.correspondent.map { MetadataReference(instanceID: $0.instanceID, name: $0.name) },
            documentType: document.documentType.map { MetadataReference(instanceID: $0.instanceID, name: $0.name) },
            tagInstanceIDs: Set((document.tags ?? []).map(\.instanceID)), deadline: document.deadline,
            dismissedSuggestionDay: document.dismissedSuggestionDay, notes: document.notes,
            isFavorite: document.isFavorite, serialNumber: document.serialNumber)
    }
}
