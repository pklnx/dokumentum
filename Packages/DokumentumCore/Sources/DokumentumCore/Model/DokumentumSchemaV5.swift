import DokumentumKit
import Foundation
import SwiftData

/// The fifth synced schema (5.0.0): V4 with the copy-order token `tiebreaker` (#32, part 1a, pklnx/dokumentum-legacy#335). It adds one
/// field, `tiebreaker` (`UUID?`), to `Document`, `Tag`, `Correspondent`, `DocumentType` and `SavedView`; nothing
/// else changes. The blob models (`DocumentFile`, `DocumentThumbnail`, `DocumentText`) get none: they are never
/// compared, and a blob follows its document. `DokumentumMigrationPlan` reaches it from V4 by one lightweight stage,
/// and `schema-v5.txt` differs from `schema-v4.txt` by five added lines (`scripts/check-schema-snapshots.py`).
///
/// **The token** tells apart two copies of one record that are equal in `id`, `instanceID` and `createdAt`, which
/// the importer makes when two devices import one folder. `CopyOrder` (Kit) orders by it. It is written **once, at
/// insert**: each `init` assigns `UUID()`, as it does for `instanceID`, and nothing sets it later, no edit, repair,
/// processing, trash or matching write included. It is not in the archive format, so an import makes a new one.
/// **No default expression, so no stored default:** a row a V4 build wrote, or that migrated from V4, holds `nil`
/// for good, and `CopyOrder` treats it as unordered. A token cannot be backfilled: two devices would each write
/// their own and the copies would never agree. The attribute is optional because CloudKit needs a default or
/// optional on every field, and a default would give every row the same value.
///
/// The models are copies of V4's; `DokumentumSchemaV1` holds the CloudKit rules, the additive-only rule and the
/// reasons for `instanceID` and `createdAt`, which hold here too. V1 to V4 stay as they are, so `StoreMigrationTests`
/// writes real V1 to V4 stores and opens them with this version. A change of V1 to V4 before it is deployed to
/// Production (release.md, M1, case C7) is made here identically, so every stage stays lightweight.
public enum DokumentumSchemaV5: VersionedSchema {
    public static let versionIdentifier = Schema.Version(5, 0, 0)

    public static var models: [any PersistentModel.Type] {
        [
            Document.self, DocumentFile.self, DocumentThumbnail.self, DocumentText.self, Tag.self, Correspondent.self,
            DocumentType.self, SavedView.self,
        ]
    }

    /// One archived document: its metadata only. The PDF, the thumbnail and the extracted text are records of
    /// their own (`file`, `thumbnail`, `text`), so a list never loads them: SwiftData on 27 reads every column
    /// of a fetched entity and ignores `propertiesToFetch` (measured on pklnx/dokumentum-legacy#29), so a large field here would load
    /// with every list.
    @Model
    public final class Document {
        /// Not unique (CloudKit). Duplicates by `id` are counted by the repair, not merged, until the dedupe of #32.
        public var id: UUID = UUID()
        public var instanceID: UUID = UUID()
        public var title: String = ""
        public var createdAt: Date = Date()
        /// Touched (`touch()`) by every user edit, trash and restore of the shown copy, and repair change. Whole
        /// milliseconds (pklnx/dokumentum-legacy#339); `init` gives it, `createdAt` and `documentDate` one value.
        public var modifiedAt: Date = Date()
        public var documentDate: Date = Date()
        public var isInbox: Bool = true
        public var pageCount: Int = 0
        public var fileSize: Int = 0
        /// Frozen enum `TextSource`; read and write it through `textSource`. On the document, not on its text
        /// record, so a row shows it without loading the text.
        public var textSourceRaw: String = ""
        /// Frozen enum `ProcessingState`; read and write it through `processingState`.
        public var processingStateRaw: String = "pending"
        /// The device that claimed the document for processing (step 3).
        public var processingDeviceID: String = ""
        public var processingClaimedAt: Date?
        /// SHA-256 of the original bytes (step 3).
        public var contentHash: String = ""
        public var originalFileName: String = ""
        /// Frozen enum `DocumentSource`; read and write it through `source`.
        public var sourceRaw: String = "file"
        /// Set while the document is in the trash (step 2).
        public var deletedAt: Date?
        /// The deadline's day (pklnx/dokumentum-legacy#12) as ISO 8601 `yyyy-MM-dd`; `""` is no deadline. Read it through `deadline`, which
        /// reads only the first ten characters (a later build may append a time) and never writes back a value it
        /// cannot read. A calendar day, not a `Date`: it has no time zone.
        public var deadlineDay: String = ""
        /// The deadline's optional short text ("Pay").
        public var deadlineLabel: String = ""
        /// When a user last set the day (pklnx/dokumentum-legacy#12, §3): a reminder never fires at the moment of entry.
        public var deadlineSetAt: Date?
        /// When the deadline was marked done; `nil` while it is open.
        public var deadlineDoneAt: Date?
        /// Due-date suggestions are dismissed up to this day (`yyyy-MM-dd`, the read rule of `deadlineDay`); `""` is
        /// none. Read it through `dismissedSuggestionDay`.
        public var deadlineDismissedDay: String = ""
        /// The user's notes (pklnx/dokumentum-legacy#14), as Markdown typed by hand; `""` is none. Capped by `NoteLimits` (10,000 characters
        /// and 20,000 UTF-8 bytes) when it is saved; a longer stored value (another build) is shown as it is and
        /// never cut or written back. The one capped text field of `Document`: every list read loads it (DW4), so its
        /// cost is measured (gate G1 of pklnx/dokumentum-legacy#14's plan, `ListQueryNotesMeasurement`).
        public var notes: String = ""
        /// Marked as a favorite (pklnx/dokumentum-legacy#14).
        public var isFavorite: Bool = false
        /// The archive serial number (pklnx/dokumentum-legacy#14); `0` is none. Read it through `serialNumber`: a value outside
        /// `SerialNumber.range` reads as none, and reading never writes it back. Not unique in the store (CloudKit
        /// allows no constraint): a number used twice after sync is shown, never rewritten.
        public var archiveSerialNumber: Int = 0
        /// The copy-order token (pklnx/dokumentum-legacy#335): see the type's comment. Assigned in `init`, never set again; `nil` for a row
        /// of V4.
        public var tiebreaker: UUID?

        @Relationship(deleteRule: .nullify, inverse: \Correspondent.documents)
        public var correspondent: Correspondent?
        @Relationship(deleteRule: .nullify, inverse: \DocumentType.documents)
        public var documentType: DocumentType?
        @Relationship(deleteRule: .nullify, inverse: \Tag.documents)
        public var tags: [Tag]? = []
        /// `nil` while the file has not arrived through CloudKit yet ("still downloading").
        @Relationship(deleteRule: .cascade, inverse: \DocumentFile.document)
        public var file: DocumentFile?
        @Relationship(deleteRule: .cascade, inverse: \DocumentThumbnail.document)
        public var thumbnail: DocumentThumbnail?
        /// `nil` while the text record has not arrived through CloudKit yet.
        @Relationship(deleteRule: .cascade, inverse: \DocumentText.document)
        public var text: DocumentText?

        /// **Rounds once** (pklnx/dokumentum-legacy#339): `createdAt`, `modifiedAt` and `documentDate` all get the one whole-millisecond
        /// value `CopyDates.wholeMilliseconds(createdAt)` (at or just above the millisecond, so it survives any
        /// rounding of the CloudKit mirroring). Equal values travel equally, so the exact `modifiedAt == createdAt`
        /// of "never edited" (`ClassificationFields`, `MetadataFill`) holds on every device. A caller that wants a
        /// sub-millisecond `createdAt` sets it after `init`.
        public init(id: UUID = UUID(), title: String = "", createdAt: Date = Date()) {
            let created = CopyDates.wholeMilliseconds(createdAt)
            self.id = id
            self.instanceID = UUID()
            self.tiebreaker = UUID()
            self.title = title
            self.createdAt = created
            self.modifiedAt = created
            self.documentDate = created
        }
    }

    /// The PDF of a document. Created once, at import; later steps (text layer) replace `pdfData` in place
    /// and never insert a second file for the same document.
    @Model
    public final class DocumentFile {
        public var id: UUID = UUID()
        public var instanceID: UUID = UUID()
        public var createdAt: Date = Date()
        /// The owning document's `id`, set at insert and never changed, so the repair can link a file that
        /// arrived before its document.
        public var documentID: UUID?
        @Attribute(.externalStorage)
        public var pdfData: Data?
        /// `nil` until CloudKit links it.
        public var document: Document?

        public init(documentID: UUID?, pdfData: Data?, createdAt: Date = Date()) {
            self.instanceID = UUID()
            self.documentID = documentID
            self.pdfData = pdfData
            self.createdAt = createdAt
        }
    }

    /// The thumbnail of a document; like `DocumentFile`, created once at import.
    @Model
    public final class DocumentThumbnail {
        public var id: UUID = UUID()
        public var instanceID: UUID = UUID()
        public var createdAt: Date = Date()
        /// The owning document's `id`, set at insert and never changed.
        public var documentID: UUID?
        @Attribute(.externalStorage)
        public var imageData: Data?
        /// `nil` until CloudKit links it.
        public var document: Document?

        public init(documentID: UUID?, imageData: Data?, createdAt: Date = Date()) {
            self.instanceID = UUID()
            self.documentID = documentID
            self.imageData = imageData
            self.createdAt = createdAt
        }
    }

    /// The extracted text of a document. Created once, at import, by the importing device, with an empty
    /// `extractedText` and in the same save as its document; processing writes `extractedText` in place and
    /// never inserts a second text (docs/development/data-model.md, "Data model and sync").
    @Model
    public final class DocumentText {
        public var id: UUID = UUID()
        public var instanceID: UUID = UUID()
        public var createdAt: Date = Date()
        /// The owning document's `id`, set at insert and never changed.
        public var documentID: UUID?
        /// A plain attribute: external storage applies to `Data` only.
        public var extractedText: String = ""
        /// `nil` until CloudKit links it.
        public var document: Document?

        public init(documentID: UUID?, extractedText: String = "", createdAt: Date = Date()) {
            self.instanceID = UUID()
            self.documentID = documentID
            self.extractedText = extractedText
            self.createdAt = createdAt
        }
    }

    /// A tag; tags nest through `parent`.
    @Model
    public final class Tag {
        public var id: UUID = UUID()
        public var instanceID: UUID = UUID()
        public var name: String = ""
        public var colorHex: String = "#3B82F6"
        public var createdAt: Date = Date()
        /// Set when the repair merged this tag into another (that tag's `id`): a hidden tombstone, never
        /// deleted in pklnx/dokumentum-legacy#2. Only the repair's revive rule clears it.
        public var mergedIntoID: UUID?
        /// When it became a tombstone.
        public var mergedAt: Date?
        /// Frozen enum `MatchMode` of this record's matching rule (pklnx/dokumentum-legacy#10); `""` is no rule. Read and write it
        /// through `matchMode`.
        public var matchModeRaw: String = ""
        /// The rule's words, phrase or regular expression, as the user typed it.
        public var matchPattern: String = ""
        /// The copy-order token, as on `Document`.
        public var tiebreaker: UUID?
        @Relationship(deleteRule: .nullify, inverse: \Tag.children)
        public var parent: Tag?
        /// Nullify: when a tag is deleted, its children become roots.
        @Relationship(deleteRule: .nullify)
        public var children: [Tag]? = []
        @Relationship(deleteRule: .nullify)
        public var documents: [Document]? = []

        public init(name: String, createdAt: Date = Date()) {
            self.instanceID = UUID()
            self.tiebreaker = UUID()
            self.name = name
            self.createdAt = createdAt
        }
    }

    /// Who sent a document.
    @Model
    public final class Correspondent {
        public var id: UUID = UUID()
        public var instanceID: UUID = UUID()
        public var name: String = ""
        public var createdAt: Date = Date()
        /// Tombstone, as on `Tag`.
        public var mergedIntoID: UUID?
        public var mergedAt: Date?
        /// The matching rule, as on `Tag`.
        public var matchModeRaw: String = ""
        /// The rule's words, phrase or regular expression, as the user typed it.
        public var matchPattern: String = ""
        /// The copy-order token, as on `Document`.
        public var tiebreaker: UUID?
        @Relationship(deleteRule: .nullify)
        public var documents: [Document]? = []

        public init(name: String, createdAt: Date = Date()) {
            self.instanceID = UUID()
            self.tiebreaker = UUID()
            self.name = name
            self.createdAt = createdAt
        }
    }

    /// What kind of document it is (invoice, contract, …).
    @Model
    public final class DocumentType {
        public var id: UUID = UUID()
        public var instanceID: UUID = UUID()
        public var name: String = ""
        public var createdAt: Date = Date()
        /// Tombstone, as on `Tag`.
        public var mergedIntoID: UUID?
        public var mergedAt: Date?
        /// The matching rule, as on `Tag`.
        public var matchModeRaw: String = ""
        /// The rule's words, phrase or regular expression, as the user typed it.
        public var matchPattern: String = ""
        /// The copy-order token, as on `Document`.
        public var tiebreaker: UUID?
        @Relationship(deleteRule: .nullify)
        public var documents: [Document]? = []

        public init(name: String, createdAt: Date = Date()) {
            self.instanceID = UUID()
            self.tiebreaker = UUID()
            self.name = name
            self.createdAt = createdAt
        }
    }

    /// A saved search (pklnx/dokumentum-legacy#15): its criteria as versioned JSON in `filter`, read through `SavedViewFilter(storedValue:)`,
    /// and its place in the sidebar. No relationships: the criteria name tags, correspondents and types by
    /// `instanceID` inside `filter`, so a deleted one is handled on read. A rename or a move writes only `name` or
    /// `sortOrder`, so a filter set by a newer build stays byte for byte.
    @Model
    public final class SavedView {
        /// Not unique (CloudKit), as on every entity.
        public var id: UUID = UUID()
        public var instanceID: UUID = UUID()
        /// The order's tie-break after `sortOrder` (`SavedViewOrder`).
        public var createdAt: Date = Date()
        /// At most 100 characters; `""` shows as "Untitled view".
        public var name: String = ""
        /// The sidebar order, with gaps (`SavedViewOrder`): an `Int`, not a `Double`, so a move writes one record.
        public var sortOrder: Int = 0
        /// The criteria as versioned JSON (`SavedViewCriteria.storedValue`); read it through `savedFilter`.
        public var filter: String = ""
        /// The copy-order token, as on `Document`.
        public var tiebreaker: UUID?

        public init(name: String, filter: String, sortOrder: Int, createdAt: Date = Date()) {
            self.instanceID = UUID()
            self.tiebreaker = UUID()
            self.name = name
            self.filter = filter
            self.sortOrder = sortOrder
            self.createdAt = createdAt
        }
    }
}
