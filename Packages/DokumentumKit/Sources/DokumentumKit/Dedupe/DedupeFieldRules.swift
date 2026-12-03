/// What the dedupe does with one field of a document row (#281, part 2, B10). The five rules of the issue, the three
/// that name the trash, the processing state and the processing result, which no other rule fits, and the one that
/// reads a date only to defer.
public enum DedupeFieldRule: Hashable, Sendable {
    /// Decides which row precedes (`CopyOrder.precedes`): `instanceID` and the token.
    case orderKey
    /// Must be equal (`id` is the group; `contentHash` equal and non-empty; `originalFileName` and `sourceRaw`, which
    /// defer as `inconsistent` with the hash; `title` and `documentDate`).
    case mustBeEqual
    /// Equal, or the loser's value is the model default (`""`, `nil`, `false`, `0`, `isInbox == true`).
    case equalOrDefault
    /// The loser's links or tags are a subset of the keeper's.
    case subset
    /// The trash state: both live, or both trashed with the keeper's `deletedAt` not earlier.
    case trash
    /// The loser is not being processed; the keeper's state is read for the processing result.
    case processing
    /// The loser's processing result is on the keeper (B10).
    case processingResult
    /// Read only to defer: with the order key it tells whether a reader may show the loser over the keeper, or over
    /// another row of its `instanceID` (`CopyOrder.pick`), and the planner then defers a loser that differs from it.
    /// It never picks a row.
    case readOrder
    /// Read by no decision, with the reason.
    case ignored(reason: String)
}

/// The rule of every field of `RowState.DocumentRow` (Core), and which properties of `DedupeSnapshot` carry it.
/// `DedupeClassificationTests` in `DokumentumCoreTests` fails when a field of the row has no entry here, or an entry
/// has no field, so a field added to the model later cannot be dropped silently. `DedupeFieldRulesTests` (Kit) pins
/// this table against `DedupeSnapshot`.
public enum DedupeFieldRules {
    public struct Entry: Hashable, Sendable {
        public var rule: DedupeFieldRule
        /// The properties of `DedupeSnapshot` that carry the field.
        public var snapshot: [String]
    }

    private static func entry(_ rule: DedupeFieldRule, _ snapshot: String...) -> Entry {
        Entry(rule: rule, snapshot: snapshot)
    }

    private static let claim =
        "a device's claim on the row, written by whoever starts the work; it says nothing of content"
    private static let dates =
        "a date a device reads back with another sub-millisecond part decides nothing (B1); carried, never read"

    /// By the field's name in `RowState.DocumentRow`.
    public static let documentRow: [String: Entry] = [
        "id": entry(.mustBeEqual, "id"),
        "instanceID": entry(.orderKey, "instanceID"),
        "tiebreaker": entry(.orderKey, "tiebreaker"),
        "contentHash": entry(.mustBeEqual, "contentHash"),
        "title": entry(.mustBeEqual, "title"),
        "documentDate": entry(.mustBeEqual, "documentDate"),
        "createdAt": entry(.ignored(reason: dates), "createdAt"),
        "modifiedAt": entry(.readOrder, "modifiedAt"),
        "isInbox": entry(.equalOrDefault, "isInbox"),
        "correspondent": entry(.equalOrDefault, "correspondent"),
        "documentType": entry(.equalOrDefault, "documentType"),
        "notes": entry(.equalOrDefault, "notes"),
        "isFavorite": entry(.equalOrDefault, "isFavorite"),
        "archiveSerialNumber": entry(.equalOrDefault, "archiveSerialNumber"),
        "deadlineDay": entry(.equalOrDefault, "deadlineDay"),
        "deadlineLabel": entry(.equalOrDefault, "deadlineLabel"),
        "deadlineSetAt": entry(.equalOrDefault, "deadlineSetAt"),
        "deadlineDoneAt": entry(.equalOrDefault, "deadlineDoneAt"),
        "deadlineDismissedDay": entry(.equalOrDefault, "deadlineDismissedDay"),
        "tags": entry(.subset, "tags", "hasDanglingReference"),
        "file": entry(.subset, "linkedBlobs"),
        "thumbnail": entry(.subset, "linkedBlobs"),
        "text": entry(.subset, "linkedBlobs"),
        "deletedAt": entry(.trash, "deletedAt"),
        "processingStateRaw": entry(.processing, "processingStateRaw"),
        "textSourceRaw": entry(.processingResult, "textSourceRaw"),
        "pageCount": entry(.processingResult, "pageCount"),
        "fileSize": entry(.processingResult, "fileSize"),
        "processingDeviceID": entry(.ignored(reason: claim)),
        "processingClaimedAt": entry(.ignored(reason: claim)),
        "originalFileName": entry(.mustBeEqual, "originalFileName"),
        "sourceRaw": entry(.mustBeEqual, "sourceRaw"),
    ]

    /// The properties of `DedupeSnapshot` that are no field of the row: the opaque key.
    public static let snapshotOnly: Set<String> = ["key"]
}
