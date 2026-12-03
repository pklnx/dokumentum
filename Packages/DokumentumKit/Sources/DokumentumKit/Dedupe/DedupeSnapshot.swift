import Foundation

/// One document row as the dedupe planner reads it (#32, part 2, pklnx/dokumentum-legacy#336). Core fills it from a row (part 3, #38); Kit
/// knows no model. `Key` is opaque to Kit, as in `TrashPurgeRow`: Core passes the row's `persistentModelID` (wrapped so
/// that it has an order), so a plan, its re-check and its delete meet the same row, also among copies sharing an
/// `instanceID`. `Comparable` is used for one thing only: to name a keeper and to order the operations the same way
/// whatever the input order (the last resort of `DedupePlanner`'s total key). It never decides what is deleted.
///
/// **No default values**, as `RowState.DocumentRow`: a field Core forgets to fill fails to compile instead of reading
/// as a default that lets a delete pass. Every field of `RowState.DocumentRow` has exactly one rule in
/// `DedupeFieldRules.documentRow`, and `DedupeClassificationTests` (Core) fails when a field has none.
public struct DedupeSnapshot<Key: Hashable & Comparable & Sendable>: Hashable, Sendable {
    // MARK: Identity and order
    public var key: Key
    /// The group: rows that share an `id` are copies of one document.
    public var id: UUID
    public var instanceID: UUID
    /// The copy-order token; `nil` for a row a V4 build wrote. Orders two rows of one `instanceID` only when both
    /// have one (`CopyOrder.precedes`).
    public var tiebreaker: UUID?
    /// SHA-256 of the original bytes; `""` is unknown.
    public var contentHash: String
    /// The file name the document was imported with. Set once by the importer and copied by `ArchiveImporter`; no
    /// editor, queue or repair writes it. **Must be equal** (the maintainer's decision of 2026-11-22 on #38): a copy
    /// with another name came from another import, and the group is deferred as `inconsistent`.
    public var originalFileName: String
    /// Frozen enum `DocumentSource` (scan, file, share, ...), as stored. Set once, like `originalFileName`, and under
    /// the same rule.
    public var sourceRaw: String
    /// **Carried, never read.** A date that two devices read back with another sub-millisecond part decides nothing.
    /// It is here so that a test can vary it, and so that the log of part 3 can name a row.
    public var createdAt: Date
    /// **Read only to defer.** It is one input of `CopyOrder.pick`, which says which copy a reader shows (the one
    /// edited last): the planner defers a pair when deleting the loser would change what a reader may show (4b, 4c).
    /// Dates never change which row is the keeper, and they may decide whether a pair is deferred (`DedupePlanner`).
    public var modifiedAt: Date

    // MARK: Trash and processing
    /// Set while the row is in the trash.
    public var deletedAt: Date?
    /// Frozen enum `ProcessingState`, as stored.
    public var processingStateRaw: String

    // MARK: The user's fields (the ones `DocumentEditor` writes)
    public var title: String
    public var documentDate: Date
    public var isInbox: Bool
    /// `instanceID` of the correspondent.
    public var correspondent: UUID?
    /// `instanceID` of the document type.
    public var documentType: UUID?
    public var notes: String
    public var isFavorite: Bool
    public var deadlineDay: String
    public var deadlineLabel: String
    public var deadlineSetAt: Date?
    public var deadlineDoneAt: Date?
    public var deadlineDismissedDay: String
    public var archiveSerialNumber: Int

    // MARK: The processing result
    public var textSourceRaw: String
    public var pageCount: Int
    public var fileSize: Int

    // MARK: Links
    /// The blob kinds the row links, read from the row without loading the blob.
    public var linkedBlobs: Set<BlobKind>
    /// The tags, as `instanceID`s, as pass 1 of the repair left them.
    public var tags: Set<UUID>
    /// Whether any reference of the row (correspondent, document type, a tag) points to a tombstone or to a missing
    /// target. Such a row is not deleted: pass 1 re-points it first.
    public var hasDanglingReference: Bool

    public init(
        key: Key, id: UUID, instanceID: UUID, tiebreaker: UUID?, contentHash: String, originalFileName: String,
        sourceRaw: String, createdAt: Date, modifiedAt: Date, deletedAt: Date?, processingStateRaw: String,
        title: String, documentDate: Date,
        isInbox: Bool, correspondent: UUID?, documentType: UUID?, notes: String, isFavorite: Bool, deadlineDay: String,
        deadlineLabel: String, deadlineSetAt: Date?, deadlineDoneAt: Date?, deadlineDismissedDay: String,
        archiveSerialNumber: Int, textSourceRaw: String, pageCount: Int, fileSize: Int, linkedBlobs: Set<BlobKind>,
        tags: Set<UUID>, hasDanglingReference: Bool
    ) {
        self.key = key
        self.id = id
        self.instanceID = instanceID
        self.tiebreaker = tiebreaker
        self.contentHash = contentHash
        self.originalFileName = originalFileName
        self.sourceRaw = sourceRaw
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.deletedAt = deletedAt
        self.processingStateRaw = processingStateRaw
        self.title = title
        self.documentDate = documentDate
        self.isInbox = isInbox
        self.correspondent = correspondent
        self.documentType = documentType
        self.notes = notes
        self.isFavorite = isFavorite
        self.deadlineDay = deadlineDay
        self.deadlineLabel = deadlineLabel
        self.deadlineSetAt = deadlineSetAt
        self.deadlineDoneAt = deadlineDoneAt
        self.deadlineDismissedDay = deadlineDismissedDay
        self.archiveSerialNumber = archiveSerialNumber
        self.textSourceRaw = textSourceRaw
        self.pageCount = pageCount
        self.fileSize = fileSize
        self.linkedBlobs = linkedBlobs
        self.tags = tags
        self.hasDanglingReference = hasDanglingReference
    }

    /// What `CopyOrder.precedes` reads of this row. `modifiedAt` is a constant: `precedes` does not read it, and a
    /// constant keeps the planner from ever passing it a real date.
    public var orderCopy: CopyOrder.Copy {
        CopyOrder.Copy(instanceID: instanceID, modifiedAt: .distantPast, tiebreaker: tiebreaker)
    }

    /// What `CopyOrder.pick` reads of this row: the reader's view, with the real `modifiedAt`. For `mayBeShownOver`
    /// and `mayBeShown` only.
    var readCopy: CopyOrder.Copy {
        CopyOrder.Copy(instanceID: instanceID, modifiedAt: modifiedAt, tiebreaker: tiebreaker)
    }
}

extension DedupeSnapshot {
    /// Whether this row precedes `other` in the delete order (`CopyOrder.precedes`): the same group is the caller's.
    func precedes(_ other: DedupeSnapshot) -> Bool {
        CopyOrder.precedes(orderCopy, other.orderCopy)
    }

    /// Whether a reader may show this row, not `keeper`: `CopyOrder.pick` does not put `keeper` strictly first. The
    /// two are listed with this row first, so an exact tie (the same millisecond, no token on both or equal tokens,
    /// possible only between rows of different `instanceID`) counts as "may be shown": which of two tied rows a reader
    /// shows depends on the order its fetch returns them, and the plan must not.
    func mayBeShownOver(_ keeper: DedupeSnapshot) -> Bool {
        CopyOrder.pick([readCopy, keeper.readCopy]) != 1
    }

    /// Whether a reader may show this row for its `instanceID`: `rows` are rows of it (this row among them or not), and
    /// no other one reads strictly before this one (`CopyOrder.pick` with this row listed first; a tie counts).
    func mayBeShown(among rows: [DedupeSnapshot]) -> Bool {
        CopyOrder.pick([readCopy] + rows.filter { $0.key != key }.map(\.readCopy)) == 0
    }

    /// Whether this row shows what a reader shows of `shown` (4c): the same user fields and tags; both live, or both
    /// trashed with this row's `deletedAt` not earlier than `shown`'s, so the document is in the same place and does not
    /// leave the Trash sooner; and the same `contentHash`, so it shows the same bytes.
    func showsWhatItShows(_ shown: DedupeSnapshot) -> Bool {
        guard !DedupeConditions.differ(loser: shown, keeper: self), contentHash == shown.contentHash else {
            return false
        }
        return DedupeConditions.sameTrashState(loser: shown, keeper: self)
    }

    /// Whether the row is **complete**: the file is linked and `fileSize > 0`, and the text is linked when
    /// `textSourceRaw` says there is one (any non-empty value, also one a newer build wrote). The thumbnail has no
    /// field that says it exists (a row without one is normal when the image could not be made), so it is judged only
    /// by "the keeper links one if the loser does". An empty slot mostly means "still downloading"
    /// (`DokumentumSchemaV4`, `Document.file`), and waiting for it is the point.
    var isComplete: Bool {
        linkedBlobs.contains(.file) && fileSize > 0 && (textSourceRaw.isEmpty || linkedBlobs.contains(.text))
    }

    /// Whether the processing queue may be working on the row: `processing`, or a state this build does not know (a
    /// newer build's, which an older one leaves alone, so it may be in flight).
    var isBeingProcessed: Bool {
        let state = ProcessingState(storedValue: processingStateRaw)
        return state == .processing || state == .unknown
    }
}
