import DokumentumKit
import Foundation
import SwiftData

/// The one place that edits a document's metadata (plan of pklnx/dokumentum-legacy#3, part 3): title, document date, inbox flag,
/// correspondent, type and tags, on the document with a given `instanceID`, in the main context.
///
/// - **One field per edit.** CloudKit's last writer wins per field (pklnx/dokumentum-legacy#2, I6), so an edit writes only the field
///   that changed: setting a value the document already has writes nothing and does not save. A change sets
///   its field, calls `touch()` and saves once.
/// - **The pick** (pklnx/dokumentum-legacy#339): of the rows that share the document's `instanceID` (copies the importer made on two
///   devices), the editor writes the one `CopyOrder.pick` names, the last modified, never whichever row the store
///   returns first, and only that row. `touch` takes its date from all copies (the clock rule: the later of now and
///   the latest copy's `modifiedAt` plus 1 ms), so the edited copy stays the pick.
/// - **Gone or trashed documents are not edited.** A document deleted or moved to the trash meanwhile (on this
///   device or by sync) is left alone, and the edit reports why.
/// - **New metadata reuses what is there** (`createMetadata`): a live correspondent or type with the same
///   `MetadataName.normalized` name, a tag only with the same parent and normalized name, the key of the
///   repair's pass 2. Among several such records the first in `keeperOrder` is used, the one pass 2 keeps.
///   So the editor creates none of the duplicates pass 2 would merge later.
/// - **Deadlines** (pklnx/dokumentum-legacy#12, part 2a; plan §6): a new day is a new deadline, so it also sets `deadlineSetAt` and clears
///   `deadlineDoneAt` in the same save; a label edit or a done toggle writes only its own field and never rewrites
///   `deadlineDay` (review N8), so a suffix a later build appended to the day survives it. `deadlineDismissedDay` is
///   only ever raised by this device's own writes: every write stores `max(stored, new)` (re-review N3), so a later
///   local dismissal of an earlier day, or a removal that dismisses, never lowers it; `.dismissDeadlineSuggestion` (part
///   2b) writes it by the same rule. A CloudKit import does not go through this rule: two devices that dismiss different
///   days while apart may end with the earlier one (the last writer wins), which costs at most one more Dismiss (pklnx/dokumentum-legacy#220,
///   review N5).
/// - **Notes** (pklnx/dokumentum-legacy#14, part 2): stored as typed, Markdown and line breaks included, with only the trailing whitespace and
///   newlines cut (`NoteLimits.stored`), so a blank note is `""`. A note over either cap of `NoteLimits` is refused
///   (`.tooLong`) and nothing is written. Two devices editing the same note: the last writer wins, for the whole note.
/// - **Favorites** (pklnx/dokumentum-legacy#14, part 3): `.favorite` writes only `isFavorite`. A trashed favorite keeps the flag.
/// - **Archive serial numbers** (pklnx/dokumentum-legacy#14, part 3; plan §5, Revision 1 R1.5, Q8): set by hand only, never on import.
///   Numbers are not unique in the store (CloudKit allows no constraint), so the editor guards them:
///   1. **"Assign Next Number"** takes the highest number in the store plus one, trashed and expired documents included,
///      read with one fetch (`archiveSerialNumber` from 1 to 999,999, highest first, limit 1): a stored value outside
///      the range, which reads as no number, never makes the next one invalid. Past 999,999, `.noSerialNumberLeft`.
///      **Every row counts, a hidden copy's number too** (pklnx/dokumentum-legacy#339, maintainer, 2026-11-21): it can only raise the next
///      number, never cause a clash, and a number that could come back when that copy becomes the pick is never
///      handed out twice.
///   2. **A typed number** another document has is refused. Records with the document's own `instanceID` are skipped:
///      a copy holds the same number. **Only the shown copy holds a number:** a holder counts if it is the pick of its
///      `instanceID` (`DocumentCopies`) and the pick has the number; a hidden copy's number counts for nothing while
///      that copy stays hidden.
///   3. **A trashed document keeps its number reserved until the purge** (Q8). One in the Trash is named
///      (`.serialNumberInUse`); one whose time in the Trash has run out (`TrashRetention`) is not, since nobody can find
///      it (`.serialNumberReserved`, T11). The trash state read is the pick's.
///
///   A number given out on two devices offline is shown after sync (`SerialNumberCollisions`) and never rewritten:
///   nothing here or in any background writer renumbers a document.
/// - **A failed save is rolled back.** Otherwise the change would stay pending in the main context, the library
///   would show it as saved, and the next edit's save (or an autosave) would write it after all.
@MainActor
public struct DocumentEditor {
    /// One edit of one field.
    public enum Change: Sendable, Equatable {
        /// The title, without the whitespace around it (`normalizedTitle`).
        case title(String)
        case documentDate(Date)
        case inbox(Bool)
        /// A live correspondent's `instanceID`, or `nil` for none.
        case correspondent(UUID?)
        /// A live document type's `instanceID`, or `nil` for none.
        case documentType(UUID?)
        /// Adds (`true`) or removes (`false`) the live tag with this `instanceID`. Removing it also removes the
        /// document's references to tombstones merged into it, which the library shows as that tag.
        case tag(UUID, Bool)
        /// Sets the deadline's day and label (pklnx/dokumentum-legacy#12), the label without the whitespace around it. A day other than the
        /// one the document reads is a new deadline: it also sets `deadlineSetAt` to now and clears `deadlineDoneAt`.
        /// The day it already reads writes only a changed label, and leaves the stored day string as it is.
        case deadline(DeadlineDay, label: String)
        /// Sets only the deadline's day (the info panel's date picker; review N1 of pklnx/dokumentum-legacy#219): a day other than the one the
        /// document reads is a new deadline (`deadlineSetAt` now, `deadlineDoneAt` cleared); the label stays as stored.
        /// A document without a deadline gets one with an empty label.
        case deadlineDay(DeadlineDay)
        /// Sets only the deadline's label, without the whitespace around it (the info panel's label field; review N1 of
        /// pklnx/dokumentum-legacy#219). It never carries a day, so a caller's stale day can never be written back: it writes only
        /// `deadlineLabel`, never the day, `deadlineSetAt` or `deadlineDoneAt`. `.noDeadline` without a deadline.
        case deadlineLabel(String)
        /// Removes the deadline: empties `deadlineDay`, `deadlineLabel`, `deadlineSetAt` and `deadlineDoneAt`. With a
        /// day, the same save also dismisses due-date suggestions up to it (review N9: removing the deadline that a
        /// suggestion set must not offer it again), by the `max` rule.
        case clearDeadline(dismissing: DeadlineDay?)
        /// Marks the deadline done (`true`, `deadlineDoneAt` = now) or open again (`false`); writes only
        /// `deadlineDoneAt`. A document without a deadline reports `.noDeadline`.
        case deadlineDone(Bool)
        /// Dismisses due-date suggestions up to this day (pklnx/dokumentum-legacy#12, part 2b; plan §5, review B3): writes only
        /// `deadlineDismissedDay`, by the `max` rule, so a day at or before the stored one writes nothing. It syncs, so
        /// the other device offers that suggestion no more either (maintainer decision Q2).
        case dismissDeadlineSuggestion(DeadlineDay)
        /// Sets the notes (pklnx/dokumentum-legacy#14, part 2): the text as typed, with the trailing whitespace and newlines cut
        /// (`NoteLimits.stored`). Over either cap of `NoteLimits`, `.tooLong` and nothing is written.
        case notes(String)
        /// Adds the document to the favorites (`true`) or removes it (pklnx/dokumentum-legacy#14, part 3); writes only `isFavorite`.
        case favorite(Bool)
        /// Sets the archive serial number (pklnx/dokumentum-legacy#14, part 3), or clears it (`nil`, stored as `0`). A number outside
        /// `SerialNumber.range` is `.invalidSerialNumber`; one another document has is `.serialNumberInUse` or
        /// `.serialNumberReserved`. Nothing is written then.
        case serialNumber(Int?)
        /// "Assign Next Number" (pklnx/dokumentum-legacy#14, part 3): the highest number in the store plus one.
        case assignNextSerialNumber
    }

    /// What an edit did.
    public enum Outcome: Sendable, Equatable {
        /// The field changed and was saved.
        case saved
        /// The document already had that value: nothing was written.
        case unchanged
        /// No document with that `instanceID` (deleted meanwhile).
        case noDocument
        /// The document is in the trash: trashed documents are not edited.
        case trashed
        /// The correspondent, type or tag is not a live record (gone or merged meanwhile).
        case noMetadata
        /// A done toggle on a document that has no deadline (removed meanwhile, on this device or by sync).
        case noDeadline
        /// Notes over a cap of `NoteLimits` (pklnx/dokumentum-legacy#14, part 2): nothing was written.
        case tooLong
        /// The archive serial number is another document's, the one with this `instanceID` (the oldest, when several
        /// documents have it; a document holds it only through its shown copy): in the library or in the Trash. Nothing
        /// was written.
        case serialNumberInUse(instanceID: UUID)
        /// The archive serial number is held only by documents whose time in the Trash has run out: reserved until
        /// the purge deletes them (Q8, T11). Nothing was written.
        case serialNumberReserved
        /// The number is outside `SerialNumber.range`. Nothing was written.
        case invalidSerialNumber
        /// "Assign Next Number" with 999,999 in use: no number is left above the highest. Nothing was written.
        case noSerialNumberLeft
    }

    public enum MetadataError: Error, Equatable {
        /// The name is empty after trimming.
        case emptyName
    }

    public let context: ModelContext
    private let now: () -> Date
    private let saveContext: (ModelContext) throws -> Void
    /// The Trash's rule and the moment it is read at: which holders of a number have expired (guard 3).
    private var retention: TrashRetention
    private var moment: () -> TrashRetention.Moment

    /// - Parameters:
    ///   - context: the main context, so the library's read sees the edit at once.
    ///   - now: the clock for `modifiedAt` and a new record's `createdAt`.
    ///   - retention: the Trash's rule, for the archive serial number's reserved numbers (`.serialNumberReserved`).
    ///   - moment: the moment `retention` is read at; the system's at `now` by default.
    ///   - save: saves the context; tests pass one that fails.
    public init(
        context: ModelContext, now: @escaping () -> Date = { Date() }, retention: TrashRetention = .standard,
        moment: (() -> TrashRetention.Moment)? = nil,
        save: @escaping (ModelContext) throws -> Void = { try $0.save() }
    ) {
        self.context = context
        self.now = now
        self.retention = retention
        self.moment = moment ?? { TrashRetention.Moment.system(now: now()) }
        saveContext = save
    }

    /// This editor with the Trash's rule and moment of the library (`LibraryModel`), so a document the library hides as
    /// expired is one whose number the editor reports as reserved.
    public func expiring(by retention: TrashRetention, at moment: @escaping () -> TrashRetention.Moment)
        -> DocumentEditor
    {
        var editor = self
        editor.retention = retention
        editor.moment = moment
        return editor
    }

    /// Applies `change` to the document with `instanceID`.
    @discardableResult
    public func apply(_ change: Change, to instanceID: UUID) throws -> Outcome {
        guard let (document, latestCopy) = try fetchDocument(instanceID) else { return .noDocument }
        guard document.deletedAt == nil else { return .trashed }
        switch change {
        case .title(let title):
            let title = normalizedTitle(title)
            guard document.title != title else { return .unchanged }
            document.title = title
        case .documentDate(let date):
            guard document.documentDate != date else { return .unchanged }
            document.documentDate = date
        case .inbox(let isInbox):
            guard document.isInbox != isInbox else { return .unchanged }
            document.isInbox = isInbox
        case .correspondent(let target):
            guard document.correspondent?.instanceID != target else { return .unchanged }
            if let target {
                guard let record = try fetchLive(Correspondent.self, target) else { return .noMetadata }
                document.correspondent = record
            } else {
                document.correspondent = nil
            }
        case .documentType(let target):
            guard document.documentType?.instanceID != target else { return .unchanged }
            if let target {
                guard let record = try fetchLive(DocumentType.self, target) else { return .noMetadata }
                document.documentType = record
            } else {
                document.documentType = nil
            }
        case .tag(let target, true):
            let tags = document.tags ?? []
            guard !tags.contains(where: { $0.instanceID == target }) else { return .unchanged }
            guard let record = try fetchLive(Tag.self, target) else { return .noMetadata }
            document.tags = tags + [record]
        case .tag(let target, false):
            let tags = document.tags ?? []
            let removed = try tagsShownAs(target, among: tags)
            guard !removed.isEmpty else { return .unchanged }
            document.tags = tags.filter { !removed.contains($0.instanceID) }
        case .deadline(let day, let label):
            let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if document.deadline?.day == day {
                guard document.deadlineLabel != label else { return .unchanged }
                document.deadlineLabel = label
            } else {
                setNewDay(day, of: document)
                if document.deadlineLabel != label { document.deadlineLabel = label }
            }
        case .deadlineDay(let day):
            guard document.deadline?.day != day else { return .unchanged }
            setNewDay(day, of: document)
        case .deadlineLabel(let label):
            guard document.deadline != nil else { return .noDeadline }
            let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard document.deadlineLabel != label else { return .unchanged }
            document.deadlineLabel = label
        case .clearDeadline(let dismissed):
            let raisesDismissal = dismissed.map { Self.raises(document.deadlineDismissedDay, to: $0) } ?? false
            guard
                !document.deadlineDay.isEmpty || !document.deadlineLabel.isEmpty || document.deadlineSetAt != nil
                    || document.deadlineDoneAt != nil || raisesDismissal
            else { return .unchanged }
            if !document.deadlineDay.isEmpty { document.deadlineDay = "" }
            if !document.deadlineLabel.isEmpty { document.deadlineLabel = "" }
            if document.deadlineSetAt != nil { document.deadlineSetAt = nil }
            if document.deadlineDoneAt != nil { document.deadlineDoneAt = nil }
            if let dismissed, raisesDismissal { document.deadlineDismissedDay = dismissed.storedValue }
        case .deadlineDone(let isDone):
            guard document.deadline != nil else { return .noDeadline }
            guard (document.deadlineDoneAt != nil) != isDone else { return .unchanged }
            document.deadlineDoneAt = isDone ? now() : nil
        case .dismissDeadlineSuggestion(let day):
            guard Self.raises(document.deadlineDismissedDay, to: day) else { return .unchanged }
            document.deadlineDismissedDay = day.storedValue
        case .notes(let notes):
            let notes = NoteLimits.stored(notes)
            guard NoteLimits.fits(notes) else { return .tooLong }
            guard document.notes != notes else { return .unchanged }
            document.notes = notes
        case .favorite(let isFavorite):
            guard document.isFavorite != isFavorite else { return .unchanged }
            document.isFavorite = isFavorite
        case .serialNumber(nil):
            guard document.serialNumber != nil else { return .unchanged }
            document.archiveSerialNumber = SerialNumber.noneStoredValue
        case .serialNumber(let value?):
            guard let number = SerialNumber(value) else { return .invalidSerialNumber }
            guard document.serialNumber != number else { return .unchanged }
            if let refusal = try refusal(of: number, for: instanceID) { return refusal }
            document.archiveSerialNumber = number.storedValue
        case .assignNextSerialNumber:
            let highest = try highestSerialNumber()?.value ?? 0
            guard let next = SerialNumber(highest + 1) else { return .noSerialNumberLeft }
            document.archiveSerialNumber = next.storedValue
        }
        document.touch(now(), latestCopy: latestCopy)
        try save()
        return .saved
    }

    /// The live record of `kind` named `name`: an existing one with the same merge key, or a new one, saved.
    /// New tags are top level. Returns its `instanceID`. Existing records are read through their **picks**
    /// (`MetadataCopies.picks`, pklnx/dokumentum-legacy#331), the pick taken before its liveness, name and parent are read, as the sidebar
    /// lists them.
    public func createMetadata(kind: MetadataKind, name: String) throws -> UUID {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = MetadataName.normalized(name)
        guard !key.isEmpty else { throw MetadataError.emptyName }
        switch kind {
        case .correspondent:
            let existing = MetadataCopies.picks(try context.fetch(FetchDescriptor<Correspondent>())).filter {
                $0.isLive && MetadataName.normalized($0.name) == key
            }
            if let keeper = Self.keeper(existing, \.createdAt, \.instanceID) { return keeper.instanceID }
            return try insert(Correspondent(name: name, createdAt: now()))
        case .documentType:
            let existing = MetadataCopies.picks(try context.fetch(FetchDescriptor<DocumentType>())).filter {
                $0.isLive && MetadataName.normalized($0.name) == key
            }
            if let keeper = Self.keeper(existing, \.createdAt, \.instanceID) { return keeper.instanceID }
            return try insert(DocumentType(name: name, createdAt: now()))
        case .tag:
            let existing = MetadataCopies.picks(try context.fetch(FetchDescriptor<Tag>())).filter {
                $0.isLive && $0.parent == nil && MetadataName.normalized($0.name) == key
            }
            if let keeper = Self.keeper(existing, \.createdAt, \.instanceID) { return keeper.instanceID }
            return try insert(Tag(name: name, createdAt: now()))
        }
    }

    // MARK: Reading

    /// The pick among the rows of `instanceID`, and the latest `modifiedAt` of all of them (`nil` without copies), for the
    /// clock rule of `touch`. All rows are fetched, no `fetchLimit`, so the pick can be made (pklnx/dokumentum-legacy#339).
    private func fetchDocument(_ instanceID: UUID) throws -> (document: Document, latestCopy: Date?)? {
        let rows = try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instanceID }))
        return DocumentCopies.pick(rows).map { ($0, DocumentCopies.latestModifiedAt(rows)) }
    }

    /// The highest archive serial number in the store, trashed and expired documents included (guard 1): one fetch,
    /// only values in `SerialNumber.range`, highest first, limit 1.
    func highestSerialNumber() throws -> SerialNumber? {
        let lowest = SerialNumber.range.lowerBound
        let highest = SerialNumber.range.upperBound
        var descriptor = FetchDescriptor<Document>(
            predicate: #Predicate { $0.archiveSerialNumber >= lowest && $0.archiveSerialNumber <= highest },
            sortBy: [SortDescriptor(\.archiveSerialNumber, order: .reverse)])
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first?.serialNumber
    }

    /// Why `number` cannot go to the document with `instanceID`, or `nil` when no other document has it (guards 2 and
    /// 3): records with its own `instanceID` are skipped; a holder in the library or the Trash is named, the oldest
    /// first; holders whose time in the Trash has run out only reserve it. **Only the shown copy holds a number**
    /// (pklnx/dokumentum-legacy#339): the rows with the number are found first, then every `Document` row of their `instanceID`s (no blob), and
    /// a holder counts only if it is the pick of its `instanceID` and the pick has the number. The expiry reads the
    /// pick's `deletedAt`; the order of the named holder stays `createdAt`, then `instanceID`.
    private func refusal(of number: SerialNumber, for instanceID: UUID) throws -> Outcome? {
        let value = number.storedValue
        let found = try context.fetch(
            FetchDescriptor<Document>(
                predicate: #Predicate { $0.archiveSerialNumber == value && $0.instanceID != instanceID }))
        guard !found.isEmpty else { return nil }
        let holders = DocumentCopies.picks(try DocumentCopies.fetchAll(Set(found.map(\.instanceID)), in: context))
            .filter { $0.archiveSerialNumber == value }
        guard !holders.isEmpty else { return nil }
        let moment = moment()
        let visible = holders.filter { holder in
            holder.deletedAt.map { !retention.isExpired(deletedAt: $0, at: moment) } ?? true
        }
        let named = visible.min { lhs, rhs in
            lhs.createdAt != rhs.createdAt
                ? lhs.createdAt < rhs.createdAt : lhs.instanceID.uuidString < rhs.instanceID.uuidString
        }
        return named.map { .serialNumberInUse(instanceID: $0.instanceID) } ?? .serialNumberReserved
    }

    /// The pick among every row of `instanceID` (`MetadataCopies.pick`, pklnx/dokumentum-legacy#331), only if the pick is live: a tombstone
    /// pick next to a live hidden copy links nothing, as the sidebar does not offer it. All rows are fetched, no
    /// `fetchLimit`, so the pick can be made.
    private func fetchLive(_: Correspondent.Type, _ instanceID: UUID) throws -> Correspondent? {
        livePick(
            try context.fetch(FetchDescriptor<Correspondent>(predicate: #Predicate { $0.instanceID == instanceID })))
    }

    private func fetchLive(_: DocumentType.Type, _ instanceID: UUID) throws -> DocumentType? {
        livePick(
            try context.fetch(FetchDescriptor<DocumentType>(predicate: #Predicate { $0.instanceID == instanceID })))
    }

    private func fetchLive(_: Tag.Type, _ instanceID: UUID) throws -> Tag? {
        livePick(try context.fetch(FetchDescriptor<Tag>(predicate: #Predicate { $0.instanceID == instanceID })))
    }

    private func livePick<T: MetadataCopy>(_ rows: [T]) -> T? {
        MetadataCopies.pick(rows).flatMap { $0.isLive ? $0 : nil }
    }

    /// The `instanceID`s among `tags` that the library shows as the live tag `target`: the tag itself, and
    /// tombstones whose `mergedIntoID` chain ends at it (`LibraryMapping`). **A tombstone is decided by the pick**
    /// (pklnx/dokumentum-legacy#331, pick, then filter): a linked row is one when the pick of its `instanceID` is merged, also when the row
    /// itself is a live hidden copy, as the library shows it. The chains are read only when the document refers to a
    /// tombstone.
    private func tagsShownAs(_ target: UUID, among tags: [Tag]) throws -> Set<UUID> {
        let linked = Set(tags.map(\.instanceID))
        var shown = linked.filter { $0 == target }
        let tombstones = try linked.subtracting(shown).filter { instanceID in
            let rows = try context.fetch(FetchDescriptor<Tag>(predicate: #Predicate { $0.instanceID == instanceID }))
            return MetadataCopies.pick(rows)?.isLive == false
        }
        guard !tombstones.isEmpty else { return shown }
        let metadata = try StoreLibrarySource.metadata(in: context).filter { $0.kind == .tag }
        let chains = MetadataChains(RepairSnapshot(metadata: metadata))
        for tombstone in tombstones {
            if case .live(let end)? = chains.end(of: tombstone), end == target {
                shown.insert(tombstone)
            }
        }
        return shown
    }

    // MARK: Writing

    /// A new deadline day: the day, `deadlineSetAt` now, and `deadlineDoneAt` cleared, in the caller's one save.
    private func setNewDay(_ day: DeadlineDay, of document: Document) {
        document.deadlineDay = day.storedValue
        document.deadlineSetAt = now()
        if document.deadlineDoneAt != nil { document.deadlineDoneAt = nil }
    }

    private func insert(_ record: some PersistentModel & MetadataRecord) throws -> UUID {
        context.insert(record)
        try save()
        return record.instanceID
    }

    /// Saves, or discards every unsaved change of the context and rethrows: nothing of a failed edit stays
    /// pending for a later save. The editor's own changes are the only ones the main context holds unsaved.
    private func save() throws {
        do {
            try saveContext(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Whether writing `day` as the dismissed day raises it: the `max(stored, new)` rule (re-review N3 of pklnx/dokumentum-legacy#12's plan).
    /// A stored value that does not read as a day (the read rule) counts as none, so any day raises it.
    static func raises(_ stored: String, to day: DeadlineDay) -> Bool {
        guard let current = DeadlineDay(storedValue: stored) else { return true }
        return day > current
    }

    /// The first record in `keeperOrder`: oldest `createdAt`, then the smallest `instanceID.uuidString`.
    private static func keeper<T>(_ records: [T], _ createdAt: KeyPath<T, Date>, _ instanceID: KeyPath<T, UUID>)
        -> T?
    {
        records.min { lhs, rhs in
            lhs[keyPath: createdAt] != rhs[keyPath: createdAt]
                ? lhs[keyPath: createdAt] < rhs[keyPath: createdAt]
                : lhs[keyPath: instanceID].uuidString < rhs[keyPath: instanceID].uuidString
        }
    }
}

/// A tag, correspondent or type: what `createMetadata` returns of it.
protocol MetadataRecord {
    var instanceID: UUID { get }
}

extension Correspondent: MetadataRecord {}
extension DocumentType: MetadataRecord {}
extension Tag: MetadataRecord {}
