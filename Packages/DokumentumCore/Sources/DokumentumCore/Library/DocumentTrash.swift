import DokumentumKit
import Foundation
import SwiftData

/// The trash (plan of pklnx/dokumentum-legacy#3, part 4): moves documents into it, restores them, and empties it. With the automatic purge
/// (`TrashPurger`, pklnx/dokumentum-legacy#16 part 1b) **the only code outside DEBUG tools that deletes a `Document`.**
///
/// - **Move and restore** set or clear `deletedAt` and call `touch()`; every other field stays as it was, the
///   inbox flag included, so a restored document comes back where it was. One save per call, none if nothing
///   changed. They work in the main context, so the library's read sees them at once.
/// - **Copies** (pklnx/dokumentum-legacy#339, #32): a document can have copies, rows that share its `instanceID`. Move and restore set
///   `deletedAt` on every copy they set it on (the filters: live for a move, trashed and not expired for a restore),
///   but call `touch` **only on the pick**, chosen among **all** copies before any filter, and only if the pick is
///   among the rows that change. Touching every copy would give them one `modifiedAt` and leave the token to decide,
///   so the edited copy could lose. If the pick is not among them (a mixed trash), nothing is touched, and the
///   `instanceID` is still returned, because rows changed and the undo notice needs it. **Mixed trash:** a trashed
///   pick hides a live copy; when the purge or Empty Trash deletes the pick, the live copy is the pick and the
///   document is back in the library (the maintainer's decision, 2026-11-21; nothing is lost).
/// - **Retention** (pklnx/dokumentum-legacy#16, part 1a; `TrashRetention`): a trashed document leaves the Trash on the local day
///   `day(deletedAt) + 30`. **Restore refuses it from that day on**, for every caller, so no device on this build
///   brings back a document that the purge (part 1b, pklnx/dokumentum-legacy#237) may delete: on day 37 at the earliest, only on a device
///   whose purge can run, and on a CloudKit store only after a later import (`TrashPurger`). Until then an expired
///   document stays in the store, unseen.
/// - **Empty Trash** takes the set of `instanceID`s the confirmation showed. Right before deleting, it reads
///   them again from the store, in a context of its own, and deletes only those that are still in the trash: a
///   document restored meanwhile (on this device, or on another one and imported since) stays, and so does one
///   trashed after the confirmation was shown. The delete runs in a second fresh context, as the purge's does
///   (`TrashPurge`, pklnx/dokumentum-legacy#247). One save.
/// - **What goes with a document:** its linked `DocumentFile`, `DocumentThumbnail` and `DocumentText`, by the
///   model's cascade. Tags, correspondents and types stay. A file, thumbnail or text that is not linked to its
///   document at that moment (still arriving by sync) is not deleted: it stays as an orphan the repair counts,
///   until #4 (plan of pklnx/dokumentum-legacy#3, T7).
@MainActor
public struct DocumentTrash {
    public let context: ModelContext
    private let now: () -> Date
    private let retention: TrashRetention
    private let moment: @MainActor () -> TrashRetention.Moment
    private let hooks: Hooks

    /// Test seams for Empty Trash (pklnx/dokumentum-legacy#247); empty in the app. Each runs synchronously inside `emptyTrash`.
    public struct Hooks {
        /// After the read, before the delete context fetches the documents, with those documents.
        public var beforeDeleteFetch: (@MainActor ([PersistentIdentifier]) -> Void)?
        /// After the delete, before the save, with the documents about to be deleted.
        public var beforeSave: (@MainActor ([PersistentIdentifier]) -> Void)?

        public init(
            beforeDeleteFetch: (@MainActor ([PersistentIdentifier]) -> Void)? = nil,
            beforeSave: (@MainActor ([PersistentIdentifier]) -> Void)? = nil
        ) {
            self.beforeDeleteFetch = beforeDeleteFetch
            self.beforeSave = beforeSave
        }
    }

    /// - Parameters:
    ///   - context: the main context, so the library's read sees a move or a restore at once.
    ///   - now: the clock for `deletedAt` and `modifiedAt`.
    ///   - retention: the rule `restore` checks (`TrashRetention.standard`; part 1b's Debug override changes it).
    ///   - moment: when the rule is read; in the app `AppDay`'s, the library's day. `nil` reads it from `now` in
    ///     the device's current time zone.
    ///   - hooks: Empty Trash's test seams; empty in the app.
    public init(
        context: ModelContext, now: @escaping () -> Date = { Date() }, retention: TrashRetention = .standard,
        moment: (@MainActor () -> TrashRetention.Moment)? = nil, hooks: Hooks = .init()
    ) {
        self.context = context
        self.now = now
        self.retention = retention
        self.moment = moment ?? { TrashRetention.Moment.system(now: now()) }
        self.hooks = hooks
    }

    /// Moves the documents with these `instanceID`s into the trash. Returns those it moved: a document that is
    /// gone or already in the trash is left alone. Every live copy gets `deletedAt`; only the pick is touched, by the
    /// clock rule, and only if it is one of them.
    @discardableResult
    public func moveToTrash(_ instanceIDs: Set<UUID>) throws -> Set<UUID> {
        let moves = try Self.copies(instanceIDs, in: context).compactMap { copies -> Move? in
            let live = copies.rows.filter { $0.deletedAt == nil }
            return live.isEmpty ? nil : Move(copies: copies, changed: live)
        }
        guard !moves.isEmpty else { return [] }
        let now = now()
        for move in moves {
            for document in move.changed { document.deletedAt = now }
            move.touch(now)
        }
        try context.save()
        return Set(moves.map(\.copies.instanceID))
    }

    /// Takes the documents with these `instanceID`s out of the trash. Returns those it restored: a document that
    /// is gone or not in the trash is left alone, and **one past its expiry is refused** (`TrashRetention`): it
    /// stays as it is, and the refusal is logged as a count. Every trashed copy that has not expired gets its
    /// `deletedAt` cleared; only the pick is touched, by the clock rule, and only if it is one of them.
    @discardableResult
    public func restore(_ instanceIDs: Set<UUID>) throws -> Set<UUID> {
        let all = try Self.copies(instanceIDs, in: context)
        let moment = moment()
        var refused = 0
        var moves: [Move] = []
        for copies in all {
            let trashed = copies.rows.filter { $0.deletedAt != nil }
            let unexpired = trashed.filter { document in
                document.deletedAt.map { !retention.isExpired(deletedAt: $0, at: moment) } ?? false
            }
            refused += trashed.count - unexpired.count
            if !unexpired.isEmpty { moves.append(Move(copies: copies, changed: unexpired)) }
        }
        if refused > 0 {
            Log.store.notice("Restore refused: \(refused, privacy: .public) documents past expiry")
        }
        guard !moves.isEmpty else { return [] }
        let now = now()
        for move in moves {
            for document in move.changed { document.deletedAt = nil }
            move.touch(now)
        }
        try context.save()
        return Set(moves.map(\.copies.instanceID))
    }

    /// Deletes for good the documents of `confirmed` that are still in the trash, with their linked file,
    /// thumbnail and text. Returns the `instanceID`s it deleted.
    ///
    /// The documents are read again in a new context, so the check sees the store as it is now and does not rely
    /// on the main context having merged another context's save. (Measured on this part: the main context's
    /// fetch did see another context's saved restore in tests; the own context keeps the check independent of
    /// that, e.g. of when a CloudKit import is merged.)
    ///
    /// **The delete runs in a second fresh context** (pklnx/dokumentum-legacy#247, the pattern of `TrashPurge`, pklnx/dokumentum-legacy#246): it fetches each
    /// document the read found by its `persistentModelID`, with its file, thumbnail and text rows loaded, checks
    /// once more that it is still in the trash, deletes and saves once, in one synchronous step with nothing
    /// awaited. When another save deletes the same document and its blobs inside that step (the other device's
    /// purge or Empty Trash, arriving by import), a context holding the cascaded blobs as unloaded faults traps
    /// at the save ("backing data could no longer be found"); with them loaded, the save succeeds and the document
    /// is deleted once (`DocumentTrashRaceTests`). A document gone by the delete fetch is skipped, and so is one
    /// restored by then. **Residual:** a restore saved by another context between this delete and this save is
    /// lost; the document is deleted (pinned in `DocumentTrashRaceTests`).
    @discardableResult
    public func emptyTrash(confirmed: Set<UUID>) throws -> Set<UUID> {
        guard !confirmed.isEmpty else { return [] }
        let reading = ModelContext(context.container)
        reading.autosaveEnabled = false
        let trashed = try Self.fetch(confirmed, in: reading).filter { $0.deletedAt != nil }.map(\.persistentModelID)
        guard !trashed.isEmpty else { return [] }
        hooks.beforeDeleteFetch?(trashed)
        let deleting = ModelContext(context.container)
        deleting.autosaveEnabled = false
        var documents: [Document] = []
        for id in trashed {
            var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.persistentModelID == id })
            descriptor.fetchLimit = 1
            descriptor.relationshipKeyPathsForPrefetching = [\.file, \.thumbnail, \.text]
            guard let document = try deleting.fetch(descriptor).first, document.deletedAt != nil else { continue }
            documents.append(document)
        }
        guard !documents.isEmpty else { return [] }
        let deleted = Set(documents.map(\.instanceID))
        for document in documents {
            deleting.delete(document)
        }
        hooks.beforeSave?(documents.map(\.persistentModelID))
        try deleting.save()
        return deleted
    }

    /// The documents with these `instanceID`s, trashed or not.
    private static func fetch(_ instanceIDs: Set<UUID>, in context: ModelContext) throws -> [Document] {
        guard !instanceIDs.isEmpty else { return [] }
        let ids = Array(instanceIDs)
        return try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { ids.contains($0.instanceID) }))
    }

    /// All rows of one `instanceID`, with its pick and the latest `modifiedAt` of all of them.
    private struct Copies {
        var instanceID: UUID
        var rows: [Document]
        var pick: Document?
        var latest: Date?
    }

    /// The rows that change for one `instanceID`, and the copies they belong to.
    private struct Move {
        var copies: Copies
        var changed: [Document]

        /// Touches the pick, by the clock rule, if it is among the changed rows (a mixed trash touches nothing).
        func touch(_ now: Date) {
            guard let pick = copies.pick, changed.contains(where: { $0 === pick }) else { return }
            pick.touch(now, latestCopy: copies.latest)
        }
    }

    /// The rows of these `instanceID`s grouped per `instanceID`, in the order of `DocumentCopies.ordered`, each with its
    /// pick chosen before any filter.
    private static func copies(_ instanceIDs: Set<UUID>, in context: ModelContext) throws -> [Copies] {
        let rows = DocumentCopies.ordered(try fetch(instanceIDs, in: context))
        let groups = Dictionary(grouping: rows, by: \.instanceID)
        var seen: Set<UUID> = []
        return rows.compactMap { row in
            guard seen.insert(row.instanceID).inserted, let group = groups[row.instanceID] else { return nil }
            return Copies(
                instanceID: row.instanceID, rows: group, pick: DocumentCopies.pick(group),
                latest: DocumentCopies.latestModifiedAt(group))
        }
    }
}
