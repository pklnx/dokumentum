import DokumentumKit
import Foundation
import SwiftData

/// How far a check or an import is: documents handled of all the folder holds. It moves forward by a whole group of
/// one `id` at a time (`ArchiveImportPlan.groups`).
public struct ArchiveImportProgress: Sendable, Equatable {
    public var done: Int
    public var total: Int

    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }
}

/// A folder that was checked (`ArchiveImporter.check`): its records and what an import would do.
public struct ArchiveImportCheck: Sendable {
    public let folder: ArchiveFolder
    public let summary: ArchiveImportSummary

    public init(folder: ArchiveFolder, summary: ArchiveImportSummary) {
        self.folder = folder
        self.summary = summary
    }
}

/// What one import did (`ArchiveImporter.run`).
public struct ArchiveImportReport: Sendable, Equatable {
    /// How the import ended. Whatever it says, every save before it stays: there is no rollback (it would be a
    /// delete), and importing the folder again continues.
    public enum End: Sendable, Equatable {
        case finished
        /// Cancelled between two groups of documents (`ArchiveImportPlan.groups`; one document each, unless the
        /// archive holds several of one `id`).
        case cancelled
        /// A read of the store, a save or a seam failed; `code` is the error's domain and code (`Log.code(of:)`).
        case failed(code: String)
        /// A group's save had no room on the device (#61, `StoreRoom`): it was not made. Earlier groups stay;
        /// importing the folder again continues.
        case noRoom
    }

    /// A saved view the import inserted with its filter as stored, because this build cannot read the filter.
    public struct UnrewrittenView: Sendable, Equatable {
        public var instanceID: UUID
        public var name: String

        public init(instanceID: UUID, name: String) {
            self.instanceID = instanceID
            self.name = name
        }
    }

    public var end = End.finished
    /// Documents inserted, each with its file, text and thumbnail.
    public var imported = 0
    /// Documents whose `instanceID` the store had, or whose `id` it had under another `instanceID`
    /// (`ArchiveImportPlan.Unit.anotherCopy`): skipped, never updated.
    public var present: [ArchiveImportItem] = []
    /// Present and in the Trash here, while the archive's document is not trashed: skipped. With
    /// `ArchiveImportPlan.Unit.anotherCopyInTrash`: every entry of its `id` is in the Trash here.
    public var presentInTrash: [ArchiveImportItem] = []
    /// Of `present` and `presentInTrash`, the documents skipped by their `id` (pklnx/dokumentum-legacy#381). Logged only.
    public var anotherCopies = 0
    /// Damaged documents: not inserted.
    public var damaged: [ArchiveImportDamage] = []
    /// Documents whose file or text record the store already had: not inserted, nothing linked. It can be transient
    /// (a record that synced in before its document).
    public var conflicts: [ArchiveImportItem] = []
    /// Further document folders of an `instanceID` the archive holds twice: not inserted.
    public var duplicates: [ArchiveImportItem] = []
    /// Documents inserted without a file: the archive names a file record but has no `document.pdf`.
    public var withoutPDF: [ArchiveImportItem] = []
    /// Documents inserted that are not `done` and have no text record: processing waits for one for ever
    /// (`ProcessingClaimRules`).
    public var waitingWithoutText: [ArchiveImportItem] = []
    /// References of inserted documents that were dropped: the record they were mapped to was deleted before the
    /// document's save.
    public var droppedReferences = 0
    /// The store's tags, correspondents and document types that archive records of the same name used. They keep
    /// every field; the archive's colours and matching rules were not imported.
    public var used: [ArchiveImportPlan.UsedRecord] = []
    public var insertedTags = 0
    public var insertedCorrespondents = 0
    public var insertedDocumentTypes = 0
    public var insertedSavedViews = 0
    /// Of the inserted views, those whose filter was rewritten to name a used record.
    public var rewrittenSavedViews = 0
    /// Of the inserted views, those whose filter this build cannot read: stored as it was. One that names a used
    /// record will show nothing once a later build can read it.
    public var unrewrittenSavedViews: [UnrewrittenView] = []
    /// How often a save was discarded and its step done again, because another save changed a tag, correspondent or
    /// document type the step was about to write.
    public var redone = 0
    /// How often the import saved: once per kind of metadata with something to insert, once per group of one `id`
    /// that inserted a document (`ArchiveImportPlan.groups`; in an archive without copies, once per inserted document),
    /// once for the saved views. An import that finds everything present saves nothing.
    public var saves = 0

    public init() {}

    /// The store records used, one per record, by kind.
    public func usedRecords(_ kind: MetadataKind) -> [ArchiveImportPlan.UsedRecord] {
        var seen: Set<UUID> = []
        return used.filter { $0.kind == kind && seen.insert($0.store).inserted }
    }
}

/// Whether the backup import may run (pklnx/dokumentum-legacy#268, P8; the app applies it, part 2): on a CloudKit store only after a CloudKit
/// import of this store succeeded in this app session (`RepairScheduler.hasCompletedImport`), because records that
/// are still on their way down would be inserted a second time under their `instanceID`. No "import anyway".
///
/// | Launch | Gate |
/// |---|---|
/// | choice `.local` or in memory | open |
/// | choice `.cloudKit`, opened `CloudKit` | open once `hasCompletedImport` is `true`; without a store identifier the scheduler ignores every event, so it stays blocked for the launch |
/// | choice `.cloudKit`, opened `local` or `local fallback` (the synced file without the mirroring: no event comes) | blocked for the launch |
///
/// **Residual:** one successful import event does not prove that a new device's first download is complete, and two
/// devices can import the same folder before they sync; copies sharing an `instanceID` can still arise (#32).
public enum ArchiveImportGate: String, Sendable, Equatable {
    case open
    case blocked

    public static func decide(
        choice: StoreChoice, opened: ArchiveStore.OpenedStore, hasCompletedImport: Bool
    ) -> ArchiveImportGate {
        switch (choice, opened) {
        case (.inMemory, _), (.local, .local), (.local, .localFallback), (.local, .inMemory), (.local, .sampleData):
            .open
        case (.cloudKit, .cloudKit):
            hasCompletedImport ? .open : .blocked
        case (.cloudKit, _), (.local, .cloudKit):
            .blocked
        }
    }
}

/// The backup import (pklnx/dokumentum-legacy#268, part 1): inserts the records of an archive folder (`ArchiveFormat`,
/// `docs/development/archive-format.md`) that the store does not have. The decisions are DokumentumKit's
/// `ArchiveImportPlan`; this type reads the store, asks there, and writes.
///
/// **Restore = insert what is missing; never change a field of an existing row** (the rule of `DocumentImporter`).
/// `id`, `instanceID` and `createdAt` come from the archive, also for the file and text records; every field of
/// `document.json` is written as stored (`modifiedAt` too: no `touch()`; `archiveSerialNumber` `null` is `0`).
///
/// - **Two phases.** `check(_:)` only reads: the folder's kind, its JSON, the manifest's counts, the `document.pdf`
///   of each document that would be inserted against `pdfByteCount` and `pdfSHA256`, and what an import would do in
///   the store as it is (the summary the user confirms). `run(_:progress:)` writes, and decides everything again in the same synchronous step as each save,
///   because sync can change the store after the summary; the hashes are checked again on the bytes it inserts.
/// - **Presence of a document** is by its `instanceID`, then by its `id` (pklnx/dokumentum-legacy#381): a copy of an `id` the store holds is
///   skipped and listed with the present ones (`ArchiveImportPlan.unit`).
/// - **Not atomic, resumable by repetition.** The saves, in order: every tag to insert with its parent, in one save;
///   every correspondent, one save; every document type, one save; then **one save per group of one `id`** (each
///   document with its file, text and thumbnail; `ArchiveImportPlan.groups`), oldest first, each in a fresh
///   `ModelContext` inside one `autoreleasepool` with nothing awaited, so the PDFs of one group are in memory at a time
///   (one PDF for a group of one); the saved views, one save. A kill leaves whole groups only, and importing the folder
///   again skips or matches them. Nothing is rolled back. A group is decided, read, decided again, built and saved
///   (`decide`). **Residual:** a row of its `id` that another save commits after the second decision and before the
///   save gives two rows of one `id`, as before pklnx/dokumentum-legacy#381; a local store's dedupe reduces them since pklnx/dokumentum-legacy#384, a CloudKit store
///   waits for 3e (#32).
/// - **A used record stays unchanged, also under a concurrent edit.** Linking a new document to a tag, correspondent
///   or document type that is already in the store makes the save write that record's row too (for the inverse
///   relationship; `ArchiveImportLinkMeasurement`), and a context that saves over a row changed since it read it
///   writes back the whole row (`RowStates.swift`). So right before each save the importer reads the existing metadata
///   rows the step linked again in another context and compares every field with what it read; on a difference it
///   discards the step's work and does it again in a fresh context (`saveChecked`). The re-read is not atomic with
///   the save (the residual `RepairRun` and `ProcessingQueue` accept).
/// - **Processing:** `processingStateRaw` as stored; a row that is not `done` gets this device's claim, as
///   `DocumentImporter` writes it, a `done` row none.
/// - **Followers** (the search index, Spotlight, reminders, the repair) follow the saves; no code here.
/// - **Cancellation** is checked before each group and before the saved views; the report then ends `.cancelled`
///   and names what was imported. The metadata saves come before the first check, so a cancel during them still
///   inserts the tags, correspondents and document types.
/// - **Room before a group's save** (#61, part 1; `StoreRoom`): the save writes each inserted member's PDF and
///   thumbnail as external files, and a save that finds the disk full ends the app. So right before `saveChecked`
///   the group reserves the sum of its inserted members' PDFs and rendered thumbnails on the store, the free space read
///   on the store file's folder (`Hooks.free`, `TextLayer.volumeFree` in the app), and holds the reservation through the
///   save; a save that met another save (rolled back) releases it, and the next attempt reserves again. Without room
///   the import ends `.noRoom`: earlier groups stay, nothing of this group is saved, and importing again continues. A
///   store in memory is not checked.
public struct ArchiveImporter: Sendable {
    /// One save of an import.
    public enum Step: Hashable, Sendable {
        case tags
        case correspondents
        case documentTypes
        /// The one save of a group of documents of one `id`, named by the `instanceID` of the group's first member
        /// in import order, whether or not that member is inserted. For a group of one: that document.
        case document(UUID)
        case savedViews
    }

    /// Test seams; empty in the app. A seam that throws ends the import as `.failed`, with every earlier save kept:
    /// what a kill at that point leaves.
    public struct Hooks: Sendable {
        /// Reads `document.pdf` or `text.txt` in place of the coordinated read.
        public var read: (@Sendable (URL) throws -> Data)?
        /// After the three metadata saves, before the first document.
        public var afterMetadata: (@Sendable () throws -> Void)?
        /// Before each document's group's turn, once per member in import order, with the member's `instanceID`:
        /// a row a test writes here is seen by the group's decisions.
        public var beforeDocument: (@Sendable (UUID) throws -> Void)?
        /// After a step changed its context and before its check and save, once per save: a test saves another
        /// context's edit here.
        public var beforeSave: (@Sendable (Step) throws -> Void)?
        /// After a committed save, with only the document instanceIDs actually inserted by it.
        /// Awaited outside the synchronous decide/build/save step, before the next group. A failure keeps
        /// that save in the report and ends the run; the fallback record must not silently lose later groups.
        public var afterSave: (@Sendable (Step, _ inserted: [UUID]) async throws -> Void)?
        /// Both figures of the free space before a group's save (#61); `nil` reads `TextLayer.volumeFree`.
        public var free: StoreRoom.Reader?
        /// A group's save only: after its reservation was granted, right before the save (#61).
        public var insideReservation: (@Sendable (Step) throws -> Void)?

        public init(
            read: (@Sendable (URL) throws -> Data)? = nil, afterMetadata: (@Sendable () throws -> Void)? = nil,
            beforeDocument: (@Sendable (UUID) throws -> Void)? = nil,
            beforeSave: (@Sendable (Step) throws -> Void)? = nil,
            afterSave: (@Sendable (Step, _ inserted: [UUID]) async throws -> Void)? = nil,
            free: StoreRoom.Reader? = nil, insideReservation: (@Sendable (Step) throws -> Void)? = nil
        ) {
            self.read = read
            self.afterMetadata = afterMetadata
            self.beforeDocument = beforeDocument
            self.beforeSave = beforeSave
            self.afterSave = afterSave
            self.free = free
            self.insideReservation = insideReservation
        }
    }

    /// Renders a document's thumbnail from its PDF; `Thumbnail.make(fromPDF:)` in the app.
    public typealias ThumbnailMaker = @Sendable (Data) -> Data?

    /// A step whose save met another save of its metadata rows this often gives up; the import ends `.failed` and can
    /// be repeated.
    static let maximumAttempts = 5

    /// A step met another save of its rows `maximumAttempts` times.
    struct TooManyConcurrentSaves: Error {}

    /// A group's save had no room (#61): `run` ends `.noRoom`.
    struct NoRoom: Error {}

    private let container: ModelContainer
    private let deviceID: String
    private let now: @Sendable () -> Date
    private let makeThumbnail: ThumbnailMaker
    private let hooks: Hooks

    /// - Parameters:
    ///   - deviceID: this device's `processingDeviceID` (`DeviceIdentity`), for the claim of rows that are not `done`.
    public init(
        container: ModelContainer, deviceID: String, now: @escaping @Sendable () -> Date = { Date() },
        makeThumbnail: @escaping ThumbnailMaker = { Thumbnail.make(fromPDF: $0) }, hooks: Hooks = Hooks()
    ) {
        self.container = container
        self.deviceID = deviceID
        self.now = now
        self.makeThumbnail = makeThumbnail
        self.hooks = hooks
    }

    // MARK: - The check

    /// Reads the folder at `url` and the store, and writes nothing. Throws `ArchiveIntegrity.Refusal` for a folder
    /// that is not imported at all, `CancellationError`, or the error of a store read.
    @concurrent
    public func check(
        _ url: URL, progress: @escaping @Sendable (ArchiveImportProgress) -> Void = { _ in }
    ) async throws -> ArchiveImportCheck {
        let folder: ArchiveFolder
        do {
            folder = try Self.coordinatedRead(at: url) { coordinated throws(ArchiveIntegrity.Refusal) in
                try ArchiveIntegrity.read(at: coordinated)
            }
        } catch {
            Log.archive.notice("Archive import: the folder was refused: \(Self.label(of: error), privacy: .public)")
            throw error
        }
        var summary = ArchiveImportSummary()
        summary.unresolved = folder.unresolved
        summary.countMismatches = ArchiveIntegrity.countMismatches(in: folder)
        summary.duplicateInstances = ArchiveIntegrity.duplicateInstances(in: folder)

        let groups = ArchiveImportPlan.groups(folder.documents)
        let total = groups.reduce(0) { $0 + $1.count }
        var done = 0
        progress(ArchiveImportProgress(done: 0, total: total))
        for group in groups {
            try Task.checkCancellation()
            // The run's own decisions, without keeping the bytes: what one save of the group would insert.
            let decided = try autoreleasepool { () throws -> [Decided] in
                let context = ModelContext(container)
                context.autosaveEnabled = false
                return try decide(group, in: context, keepingContents: false)
            }
            for (entry, outcome) in zip(group, decided) {
                let item = ArchiveImportItem(entry.document)
                switch outcome {
                case .insert: summary.new += 1
                case .skipped(let unit):
                    Self.list(
                        unit, item, present: &summary.present,
                        presentInTrash: &summary.presentInTrash, conflicts: &summary.conflicts,
                        duplicates: &summary.duplicates, anotherCopies: &summary.anotherCopies)
                case .damaged(let reason): summary.damaged.append(.init(item: item, reason: reason))
                }
            }
            done += group.count
            progress(ArchiveImportProgress(done: done, total: total))
            await Task.yield()
        }

        try autoreleasepool {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let tags = ArchiveImportPlan.metadata(
                kind: .tag, in: folder, store: try Self.snapshots(.tag, in: context).snapshots)
            let correspondents = ArchiveImportPlan.metadata(
                kind: .correspondent, in: folder, store: try Self.snapshots(.correspondent, in: context).snapshots)
            let documentTypes = ArchiveImportPlan.metadata(
                kind: .documentType, in: folder, store: try Self.snapshots(.documentType, in: context).snapshots)
            summary.used = tags.used + correspondents.used + documentTypes.used
            summary.newTags = tags.inserts.count
            summary.newCorrespondents = correspondents.inserts.count
            summary.newDocumentTypes = documentTypes.inserts.count
            let views = Set(try context.fetch(FetchDescriptor<SavedView>()).map(\.instanceID))
            summary.newSavedViews = Set(folder.savedViews.map(\.instanceID)).subtracting(views).count
        }
        Log.archive.notice(
            """
            Archive import check: new \(summary.new, privacy: .public), present \(summary.present.count, privacy: .public), \
            in the Trash here \(summary.presentInTrash.count, privacy: .public), another copies \
            \(summary.anotherCopies, privacy: .public), damaged \
            \(summary.damaged.count, privacy: .public), conflicts \(summary.conflicts.count, privacy: .public), duplicates \
            \(summary.duplicates.count, privacy: .public), used \(summary.used.count, privacy: .public), unresolved \
            \(summary.unresolved.count, privacy: .public), count mismatches \
            \(summary.countMismatches.count, privacy: .public)
            """)
        return ArchiveImportCheck(folder: folder, summary: summary)
    }

    /// Adds a skipped document to the list its unit names: `anotherCopy` to `present` and `anotherCopyInTrash` to
    /// `presentInTrash` (no list of their own, coordinator decision of 2026-11-22), each counted in `anotherCopies`.
    private static func list(
        _ unit: ArchiveImportPlan.Unit, _ item: ArchiveImportItem, present: inout [ArchiveImportItem],
        presentInTrash: inout [ArchiveImportItem], conflicts: inout [ArchiveImportItem],
        duplicates: inout [ArchiveImportItem], anotherCopies: inout Int
    ) {
        switch unit {
        case .present: present.append(item)
        case .presentInTrash: presentInTrash.append(item)
        case .anotherCopy:
            present.append(item)
            anotherCopies += 1
        case .anotherCopyInTrash:
            presentInTrash.append(item)
            anotherCopies += 1
        case .conflict: conflicts.append(item)
        case .duplicate: duplicates.append(item)
        case .insert: break
        }
    }

    // MARK: - The import

    /// Imports the checked folder, off the caller's actor. It does not throw: the report's `end` says how it ended,
    /// and whatever it says, what was saved stays.
    @concurrent
    public func run(
        _ check: ArchiveImportCheck, progress: @escaping @Sendable (ArchiveImportProgress) -> Void = { _ in }
    ) async -> ArchiveImportReport {
        var report = ArchiveImportReport()
        do {
            try await write(check.folder, report: &report, progress: progress)
        } catch is CancellationError {
            report.end = .cancelled
        } catch is NoRoom {
            report.end = .noRoom
        } catch {
            Log.archive.error("Archive import failed: \(Log.code(of: error), privacy: .public)")
            report.end = .failed(code: Log.code(of: error))
        }
        Log.archive.notice(
            """
            Archive import \(Self.label(of: report.end), privacy: .public): imported \(report.imported, privacy: .public), \
            present \(report.present.count, privacy: .public), in the Trash here \
            \(report.presentInTrash.count, privacy: .public), another copies \(report.anotherCopies, privacy: .public), \
            damaged \(report.damaged.count, privacy: .public), conflicts \
            \(report.conflicts.count, privacy: .public), duplicates \(report.duplicates.count, privacy: .public), without \
            PDF \(report.withoutPDF.count, privacy: .public), waiting without text \
            \(report.waitingWithoutText.count, privacy: .public), dropped references \
            \(report.droppedReferences, privacy: .public), used \(report.used.count, privacy: .public), tags \
            \(report.insertedTags, privacy: .public), correspondents \(report.insertedCorrespondents, privacy: .public), \
            types \(report.insertedDocumentTypes, privacy: .public), views \(report.insertedSavedViews, privacy: .public) \
            (rewritten \(report.rewrittenSavedViews, privacy: .public), unreadable \
            \(report.unrewrittenSavedViews.count, privacy: .public)), redone \(report.redone, privacy: .public), saves \
            \(report.saves, privacy: .public)
            """)
        return report
    }

    /// The three metadata plans of one run, each as its kind's save decided it.
    struct Mapping {
        var tags = ArchiveImportPlan.Metadata(kind: .tag)
        var correspondents = ArchiveImportPlan.Metadata(kind: .correspondent)
        var documentTypes = ArchiveImportPlan.Metadata(kind: .documentType)

        func mapped(_ kind: MetadataKind, _ instanceID: UUID) -> UUID? {
            switch kind {
            case .tag: tags.mapped(instanceID)
            case .correspondent: correspondents.mapped(instanceID)
            case .documentType: documentTypes.mapped(instanceID)
            }
        }
    }

    private func write(
        _ folder: ArchiveFolder, report: inout ArchiveImportReport,
        progress: @Sendable (ArchiveImportProgress) -> Void
    ) async throws {
        var mapping = Mapping()
        mapping.tags = try autoreleasepool { try insertMetadata(.tag, of: folder, report: &report) }
        report.insertedTags = mapping.tags.inserts.count
        report.used = mapping.tags.used
        if !mapping.tags.inserts.isEmpty { try await hooks.afterSave?(.tags, []) }
        mapping.correspondents = try autoreleasepool {
            try insertMetadata(.correspondent, of: folder, report: &report)
        }
        report.insertedCorrespondents = mapping.correspondents.inserts.count
        report.used += mapping.correspondents.used
        if !mapping.correspondents.inserts.isEmpty { try await hooks.afterSave?(.correspondents, []) }
        mapping.documentTypes = try autoreleasepool {
            try insertMetadata(.documentType, of: folder, report: &report)
        }
        report.insertedDocumentTypes = mapping.documentTypes.inserts.count
        report.used += mapping.documentTypes.used
        if !mapping.documentTypes.inserts.isEmpty { try await hooks.afterSave?(.documentTypes, []) }
        try hooks.afterMetadata?()

        let groups = ArchiveImportPlan.groups(folder.documents)
        let total = groups.reduce(0) { $0 + $1.count }
        var done = 0
        progress(ArchiveImportProgress(done: 0, total: total))
        for group in groups {
            try Task.checkCancellation()
            for entry in group { try hooks.beforeDocument?(entry.document.record.instanceID) }
            let inserted = try importGroup(group, mapping: mapping, report: &report)
            if !inserted.isEmpty {
                try await hooks.afterSave?(.document(group[0].document.record.instanceID), inserted)
            }
            done += group.count
            progress(ArchiveImportProgress(done: done, total: total))
            await Task.yield()
        }
        try Task.checkCancellation()
        try autoreleasepool { try insertSavedViews(of: folder, mapping: mapping, report: &report) }
        if report.insertedSavedViews > 0 { try await hooks.afterSave?(.savedViews, []) }
    }

    // MARK: Metadata

    /// One kind's records: the plan from the store as it is now, the inserts and their one save, in one synchronous
    /// step. All tags to insert go into one save with their parents, so a kill never leaves a tag without its parent.
    private func insertMetadata(
        _ kind: MetadataKind, of folder: ArchiveFolder, report: inout ArchiveImportReport
    ) throws -> ArchiveImportPlan.Metadata {
        for _ in 0..<Self.maximumAttempts {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let store = try Self.snapshots(kind, in: context)
            let plan = ArchiveImportPlan.metadata(kind: kind, in: folder, store: store.snapshots)
            guard !plan.inserts.isEmpty else { return plan }
            var existing = Existing()
            switch kind {
            case .tag:
                try Self.insertTags(plan, of: folder, store: store.tags, into: context, existing: &existing)
            case .correspondent:
                for record in Self.oldest(folder.correspondents, \.instanceID, \.createdAt)
                where plan.inserts.contains(record.instanceID) {
                    let model = Correspondent(name: record.name, createdAt: record.createdAt)
                    (model.id, model.instanceID) = (record.id, record.instanceID)
                    (model.mergedIntoID, model.mergedAt) = (record.mergedIntoID, record.mergedAt)
                    (model.matchModeRaw, model.matchPattern) = (record.matchModeRaw, record.matchPattern)
                    context.insert(model)
                }
            case .documentType:
                for record in Self.oldest(folder.documentTypes, \.instanceID, \.createdAt)
                where plan.inserts.contains(record.instanceID) {
                    let model = DocumentType(name: record.name, createdAt: record.createdAt)
                    (model.id, model.instanceID) = (record.id, record.instanceID)
                    (model.mergedIntoID, model.mergedAt) = (record.mergedIntoID, record.mergedAt)
                    (model.matchModeRaw, model.matchPattern) = (record.matchModeRaw, record.matchPattern)
                    context.insert(model)
                }
            }
            let step: Step =
                switch kind {
                case .tag: .tags
                case .correspondent: .correspondents
                case .documentType: .documentTypes
                }
            try hooks.beforeSave?(step)
            if try saveChecked(context, existing: existing) {
                report.saves += 1
                return plan
            }
            report.redone += 1
        }
        throw TooManyConcurrentSaves()
    }

    /// The tags `plan` inserts, each under the record its parent ended at: another inserted tag, or a tag of the
    /// store (`store`, by `instanceID`), whose row state is captured in `existing` before it is linked.
    private static func insertTags(
        _ plan: ArchiveImportPlan.Metadata, of folder: ArchiveFolder, store: [UUID: Tag], into context: ModelContext,
        existing: inout Existing
    ) throws {
        var inserted: [UUID: Tag] = [:]
        var parents: [(tag: Tag, parent: UUID)] = []
        for record in oldest(folder.tags, \.instanceID, \.createdAt) {
            guard case .insert(let parent)? = plan.decisions[record.instanceID] else { continue }
            let tag = Tag(name: record.name, createdAt: record.createdAt)
            (tag.id, tag.instanceID, tag.colorHex) = (record.id, record.instanceID, record.colorHex)
            (tag.mergedIntoID, tag.mergedAt) = (record.mergedIntoID, record.mergedAt)
            (tag.matchModeRaw, tag.matchPattern) = (record.matchModeRaw, record.matchPattern)
            context.insert(tag)
            inserted[record.instanceID] = tag
            if let parent { parents.append((tag, parent)) }
        }
        for (tag, parent) in parents {
            if let other = inserted[parent] {
                tag.parent = other
            } else if let other = store[parent] {
                existing.capture(other)
                tag.parent = other
            }
        }
    }

    // MARK: Documents

    /// What the group step decided for one member.
    private enum Decided {
        case skipped(ArchiveImportPlan.Unit)
        case damaged(ArchiveIntegrity.Damage)
        /// `.insert` at both decisions, with its files as read (empty in the check).
        case insert(Contents)
    }

    /// One member's outcome in the run.
    private enum MemberOutcome {
        case skipped(ArchiveImportPlan.Unit)
        case damaged(ArchiveIntegrity.Damage)
        case inserted(withoutPDF: Bool, waitsWithoutText: Bool, dropped: Int)
    }

    /// The archive's documents of one `id`, decided in `context` (pklnx/dokumentum-legacy#381; the check and the run alike):
    /// 1. **Decide** every member against the store. The members do not see each other, so with no row of the `id` in
    ///    the store each is inserted, unless it is a duplicate, damaged or in conflict.
    /// 2. **Read** the files of each member that is `.insert` (coordinated reads, which can download from iCloud), and
    ///    check the hashes; a damaged member drops out.
    /// 3. **Decide again** every member that is still `.insert`: a fetch reads the store, so a row that another save
    ///    committed during the reads is seen. A member is inserted only if it is `.insert` at both decisions; one that
    ///    turned into another unit takes it, and one that was not `.insert` at the first keeps its first unit (its
    ///    files were never read). At this step a member also sees the file and text records of the earlier members
    ///    that are inserted, so the second of two members with one file or text `instanceID` is a conflict, as it is
    ///    when the first was saved before it.
    private func decide(
        _ group: [ArchiveImportPlan.OrderedDocument], in context: ModelContext, keepingContents: Bool
    ) throws -> [Decided] {
        let first = try group.map { try Self.unit(for: $0.document.record, isFirst: $0.isFirst, in: context) }
        var read: [Int: Contents] = [:]
        for (index, entry) in group.enumerated() where first[index] == .insert {
            let contents = try contents(of: entry.document)
            read[index] = keepingContents || contents.damage != nil ? contents : Contents()
        }
        var claimed = Claimed()
        var decided: [Decided] = []
        for (index, entry) in group.enumerated() {
            guard let contents = read[index] else {
                decided.append(.skipped(first[index]))
                continue
            }
            if let damage = contents.damage {
                decided.append(.damaged(damage))
                continue
            }
            let record = entry.document.record
            let again = try Self.unit(for: record, isFirst: entry.isFirst, in: context, claimed: claimed)
            guard again == .insert else {
                decided.append(.skipped(again))
                continue
            }
            if let file = record.file?.instanceID { claimed.files.insert(file) }
            if let text = record.text?.instanceID { claimed.texts.insert(text) }
            decided.append(.insert(contents))
        }
        return decided
    }

    /// One group's turn, each attempt in a fresh context inside one `autoreleasepool`, with nothing awaited.
    private func importGroup(
        _ group: [ArchiveImportPlan.OrderedDocument], mapping: Mapping, report: inout ArchiveImportReport
    ) throws -> [UUID] {
        for _ in 0..<Self.maximumAttempts {
            guard let outcomes = try autoreleasepool(invoking: { try insertGroup(group, mapping: mapping) }) else {
                report.redone += 1
                continue
            }
            var inserted: [UUID] = []
            for (entry, outcome) in zip(group, outcomes) {
                let item = ArchiveImportItem(entry.document)
                switch outcome {
                case .skipped(let unit):
                    Self.list(
                        unit, item, present: &report.present, presentInTrash: &report.presentInTrash,
                        conflicts: &report.conflicts, duplicates: &report.duplicates,
                        anotherCopies: &report.anotherCopies)
                case .damaged(let reason): report.damaged.append(.init(item: item, reason: reason))
                case .inserted(let withoutPDF, let waitsWithoutText, let dropped):
                    inserted.append(entry.document.record.instanceID)
                    report.imported += 1
                    report.droppedReferences += dropped
                    if withoutPDF { report.withoutPDF.append(item) }
                    if waitsWithoutText { report.waitingWithoutText.append(item) }
                }
            }
            if !inserted.isEmpty { report.saves += 1 }
            return inserted
        }
        throw TooManyConcurrentSaves()
    }

    /// Decides the group (`decide`), builds every member to insert and saves them in one save. `nil`: another save
    /// changed a metadata row this save was about to write, and nothing was saved.
    private func insertGroup(
        _ group: [ArchiveImportPlan.OrderedDocument], mapping: Mapping
    ) throws -> [MemberOutcome]? {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        // The hashes are checked again, on the bytes that are inserted.
        let decided = try decide(group, in: context, keepingContents: true)
        var existing = Existing()
        var outcomes: [MemberOutcome] = []
        var bytes: Int64 = 0
        for (entry, decision) in zip(group, decided) {
            switch decision {
            case .skipped(let unit): outcomes.append(.skipped(unit))
            case .damaged(let damage): outcomes.append(.damaged(damage))
            case .insert(let contents):
                outcomes.append(
                    try build(
                        entry.document.record, contents: contents, mapping: mapping, into: context,
                        existing: &existing, bytes: &bytes))
            }
        }
        guard outcomes.contains(where: { if case .inserted = $0 { true } else { false } }) else { return outcomes }
        let step = Step.document(group[0].document.record.instanceID)
        try hooks.beforeSave?(step)
        // The room for the group's PDFs and thumbnails (#61), held through the save, released whatever it did.
        let reservation = try reserve(bytes)
        defer { reservation?.release() }
        try hooks.insideReservation?(step)
        guard try saveChecked(context, existing: existing) else { return nil }
        return outcomes
    }

    /// Reserves `bytes` on the store (`StoreRoom`), the free space read on the store file's folder; `nil` for no bytes
    /// or a store in memory. Throws `NoRoom` without room.
    private func reserve(_ bytes: Int64) throws -> StoreRoom.Reservation? {
        guard bytes > 0, let store = StoreRoom.storeURL(of: container) else { return nil }
        let folder = StoreRoom.folder(of: store)
        let free = hooks.free ?? TextLayer.volumeFree
        guard let reservation = StoreRoom.reserve(store: store, bytes: bytes, free: { free(folder) }) else {
            throw NoRoom()
        }
        return reservation
    }

    /// Inserts one document with its file, text, thumbnail and references into `context`, unsaved; adds the bytes of
    /// its PDF and thumbnail to `bytes` (the save's external files, #61).
    private func build(
        _ record: ArchiveDocumentRecord, contents: Contents, mapping: Mapping, into context: ModelContext,
        existing: inout Existing, bytes: inout Int64
    ) throws -> MemberOutcome {
        let document = Document(id: record.id, title: record.title, createdAt: record.createdAt)
        document.instanceID = record.instanceID
        (document.modifiedAt, document.documentDate) = (record.modifiedAt, record.documentDate)
        (document.isInbox, document.pageCount, document.fileSize) = (record.isInbox, record.pageCount, record.fileSize)
        (document.textSourceRaw, document.processingStateRaw) = (record.textSourceRaw, record.processingStateRaw)
        (document.contentHash, document.originalFileName) = (record.contentHash, record.originalFileName)
        (document.sourceRaw, document.deletedAt) = (record.sourceRaw, record.deletedAt)
        (document.deadlineDay, document.deadlineLabel) = (record.deadlineDay, record.deadlineLabel)
        (document.deadlineSetAt, document.deadlineDoneAt) = (record.deadlineSetAt, record.deadlineDoneAt)
        (document.deadlineDismissedDay, document.notes) = (record.deadlineDismissedDay, record.notes)
        document.isFavorite = record.isFavorite
        document.archiveSerialNumber = record.archiveSerialNumber ?? SerialNumber.noneStoredValue
        let isDone = ProcessingState(storedValue: record.processingStateRaw) == .done
        if !isDone {
            // This device's claim, as `DocumentImporter.commit` writes it (plan.md, section 3.4).
            document.processingDeviceID = deviceID
            document.processingClaimedAt = now()
        }
        context.insert(document)

        if let file = record.file, let pdf = contents.pdf {
            let model = DocumentFile(documentID: record.id, pdfData: pdf, createdAt: file.createdAt)
            (model.id, model.instanceID) = (file.id, file.instanceID)
            context.insert(model)
            document.file = model
            bytes += Int64(pdf.count)
            if let imageData = makeThumbnail(pdf) {
                bytes += Int64(imageData.count)
                let thumbnail = DocumentThumbnail(documentID: record.id, imageData: imageData, createdAt: now())
                context.insert(thumbnail)
                document.thumbnail = thumbnail
            }
        }
        if let text = record.text {
            let model = DocumentText(
                documentID: record.id, extractedText: contents.text ?? "", createdAt: text.createdAt)
            (model.id, model.instanceID) = (text.id, text.instanceID)
            context.insert(model)
            document.text = model
        }

        // The references: the record each ended at in its kind's save. One that is gone by now is dropped.
        var dropped = 0
        if let target = record.correspondent.flatMap({ mapping.correspondents.target(of: $0) }) {
            if let model = try Self.first(Correspondent.self, target, in: context) {
                existing.capture(model)
                document.correspondent = model
            } else {
                dropped += 1
            }
        }
        if let target = record.documentType.flatMap({ mapping.documentTypes.target(of: $0) }) {
            if let model = try Self.first(DocumentType.self, target, in: context) {
                existing.capture(model)
                document.documentType = model
            } else {
                dropped += 1
            }
        }
        var tags: [Tag] = []
        var linked: Set<UUID> = []
        for target in record.tags.compactMap({ mapping.tags.target(of: $0) }) where linked.insert(target).inserted {
            if let model = try Self.first(Tag.self, target, in: context) {
                existing.capture(model)
                tags.append(model)
            } else {
                dropped += 1
            }
        }
        document.tags = tags
        return .inserted(
            withoutPDF: record.file != nil && contents.pdf == nil, waitsWithoutText: !isDone && record.text == nil,
            dropped: dropped)
    }

    /// A document's files as read, or the damage that keeps it out.
    private struct Contents {
        var pdf: Data?
        var text: String?
        var damage: ArchiveIntegrity.Damage?
    }

    /// Reads `document.pdf` and `text.txt` and checks the PDF against `document.json`.
    private func contents(of document: ArchiveFolder.Document) throws -> Contents {
        if let damage = ArchiveIntegrity.damage(of: document) { return Contents(damage: damage) }
        var contents = Contents()
        if let url = document.pdf {
            guard let data = try read(url) else { return Contents(damage: .unreadablePDF) }
            if let damage = ArchiveIntegrity.damage(
                of: document.record, pdfByteCount: data.count, pdfSHA256: ContentHash.sha256(data))
            {
                return Contents(damage: damage)
            }
            contents.pdf = data
        }
        if let url = document.text, document.record.text != nil {
            guard let data = try read(url), let text = String(data: data, encoding: .utf8) else {
                return Contents(damage: .unreadableText)
            }
            contents.text = text
        }
        return contents
    }

    /// The file's bytes; `nil` when it cannot be read (the document is then damaged). A seam's error is thrown.
    private func read(_ url: URL) throws -> Data? {
        if let read = hooks.read { return try read(url) }
        return try? Self.coordinatedRead(at: url) { try Data(contentsOf: $0) }
    }

    // MARK: Saved views

    /// Every saved view the store does not have, in one save; a filter that names a mapped record is rewritten
    /// (`ArchiveImportPlan.filter`).
    private func insertSavedViews(
        of folder: ArchiveFolder, mapping: Mapping, report: inout ArchiveImportReport
    ) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let present = Set(try context.fetch(FetchDescriptor<SavedView>()).map(\.instanceID))
        var inserted = 0
        var rewritten = 0
        var unrewritten: [ArchiveImportReport.UnrewrittenView] = []
        for record in Self.oldest(folder.savedViews, \.instanceID, \.createdAt)
        where !present.contains(record.instanceID) {
            let filter = ArchiveImportPlan.filter(record.filter) { mapping.mapped($0, $1) }
            let view = SavedView(
                name: record.name, filter: filter.storedValue, sortOrder: record.sortOrder,
                createdAt: record.createdAt)
            (view.id, view.instanceID) = (record.id, record.instanceID)
            context.insert(view)
            inserted += 1
            switch filter {
            case .verbatim: break
            case .rewritten: rewritten += 1
            case .unreadable: unrewritten.append(.init(instanceID: record.instanceID, name: record.name))
            }
        }
        guard inserted > 0 else { return }
        try hooks.beforeSave?(.savedViews)
        try context.save()
        // Counted after the save: a failed save inserted no view.
        report.saves += 1
        report.insertedSavedViews = inserted
        report.rewrittenSavedViews = rewritten
        report.unrewrittenSavedViews = unrewritten
    }

    // MARK: - The check before a save

    /// The tags, correspondents and document types of the store that a step links its inserts to, with every field
    /// as the step's context read them.
    struct Existing {
        var read: [PersistentIdentifier: RowState] = [:]

        mutating func capture(_ tag: Tag) { read[tag.persistentModelID] = RowState.capture(tag) }
        mutating func capture(_ record: Correspondent) { read[record.persistentModelID] = RowState.capture(record) }
        mutating func capture(_ record: DocumentType) { read[record.persistentModelID] = RowState.capture(record) }
    }

    /// Saves `context`, unless another save changed or deleted one of the existing metadata rows the step linked
    /// since it read them: then it discards its changes and returns `false`. **The importer never writes over a row
    /// state it has not read** (`RowStates.swift`): every row of `existing` is read again in another context right
    /// before the save. Core Data writes those rows for the inverse relationship (`ArchiveImportLinkMeasurement`),
    /// but the check does not rest on that measurement: it covers every captured row, in `changedModelsArray` or not.
    ///
    /// **Residual:** the read and the save are two steps, so a save of another context that commits between them is
    /// not seen, as for `RepairRun` and `ProcessingQueue` (`RowStates.swift`).
    func saveChecked(_ context: ModelContext, existing: Existing) throws -> Bool {
        let written = Set(existing.read.keys)
        if !written.isEmpty {
            let stored = try Self.rowStates(written, in: ModelContext(container))
            if written.contains(where: { stored[$0] != existing.read[$0] }) {
                context.rollback()
                Log.archive.notice("An archive import save met another save of its rows and was done again")
                return false
            }
        }
        try context.save()
        return true
    }

    /// The current state of the metadata rows `ids` name, by their keys; a deleted one is missing.
    static func rowStates(
        _ ids: Set<PersistentIdentifier>, in context: ModelContext
    ) throws -> [PersistentIdentifier: RowState] {
        let ids = Array(ids)
        var states: [PersistentIdentifier: RowState] = [:]
        var tags = FetchDescriptor<Tag>(predicate: #Predicate { ids.contains($0.persistentModelID) })
        tags.relationshipKeyPathsForPrefetching = [\.parent]
        for tag in try context.fetch(tags) { states[tag.persistentModelID] = RowState.capture(tag) }
        for record in try context.fetch(
            FetchDescriptor<Correspondent>(predicate: #Predicate { ids.contains($0.persistentModelID) }))
        {
            states[record.persistentModelID] = RowState.capture(record)
        }
        for record in try context.fetch(
            FetchDescriptor<DocumentType>(predicate: #Predicate { ids.contains($0.persistentModelID) }))
        {
            states[record.persistentModelID] = RowState.capture(record)
        }
        return states
    }

    // MARK: - Reading the store

    /// The file and text records that earlier members of a group insert in the same save (`decide`).
    struct Claimed {
        var files: Set<UUID> = []
        var texts: Set<UUID> = []
    }

    /// The unit of one archive document in the store as `context` reads it. The documents are read by the archive's
    /// `instanceID` or its `id` in one fetch, no blobs: by `instanceID` first, so a store row with the archive's
    /// `instanceID` under another `id` is present (a hand-edited archive can hold one), then by `id` (pklnx/dokumentum-legacy#381). A file or
    /// text record is only counted, never fetched: a fetch would load the PDF or the text. `claimed` adds the file and
    /// text records of the earlier members of the document's group.
    static func unit(
        for record: ArchiveDocumentRecord, isFirst: Bool, in context: ModelContext, claimed: Claimed = Claimed()
    ) throws -> ArchiveImportPlan.Unit {
        guard isFirst else { return .duplicate }
        var store = ArchiveImportPlan.StoreDocuments(files: claimed.files, texts: claimed.texts)
        let (instanceID, id) = (record.instanceID, record.id)
        let rows = try context.fetch(
            FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instanceID || $0.id == id }))
        // The pick reports the trash state (pklnx/dokumentum-legacy#339): the copy the list shows.
        let others = DocumentCopies.picks(rows.filter { $0.instanceID != instanceID })
        if let document = DocumentCopies.pick(rows.filter { $0.instanceID == instanceID }) {
            store.documents[instanceID] = document.deletedAt != nil
        } else if !others.isEmpty {
            store.ids[id] = others.allSatisfy { $0.deletedAt != nil }
        } else {
            if let file = record.file?.instanceID,
                try context.fetchCount(FetchDescriptor<DocumentFile>(predicate: #Predicate { $0.instanceID == file }))
                    > 0
            {
                store.files.insert(file)
            }
            if let text = record.text?.instanceID,
                try context.fetchCount(FetchDescriptor<DocumentText>(predicate: #Predicate { $0.instanceID == text }))
                    > 0
            {
                store.texts.insert(text)
            }
        }
        return ArchiveImportPlan.unit(for: record, store: store)
    }

    /// Every record of `kind` in the store as the plan reads it, the pick of an `instanceID` only (`MetadataCopies`,
    /// pklnx/dokumentum-legacy#331, as the repair reads copies, `RowRecords`), and for tags the records by `instanceID`.
    static func snapshots(
        _ kind: MetadataKind, in context: ModelContext
    ) throws -> (snapshots: [MetadataSnapshot], tags: [UUID: Tag]) {
        switch kind {
        case .tag:
            var descriptor = FetchDescriptor<Tag>()
            descriptor.relationshipKeyPathsForPrefetching = [\.parent]
            var tags: [UUID: Tag] = [:]
            let snapshots = MetadataCopies.picks(try context.fetch(descriptor)).map { tag in
                tags[tag.instanceID] = tag
                return MetadataSnapshot(
                    kind: .tag, instanceID: tag.instanceID, id: tag.id, createdAt: tag.createdAt,
                    mergedAt: tag.mergedAt, name: tag.name, parentInstanceID: tag.parent?.instanceID,
                    mergedIntoID: tag.mergedIntoID)
            }
            return (snapshots, tags)
        case .correspondent:
            let snapshots = MetadataCopies.picks(try context.fetch(FetchDescriptor<Correspondent>()))
                .map {
                    MetadataSnapshot(
                        kind: .correspondent, instanceID: $0.instanceID, id: $0.id, createdAt: $0.createdAt,
                        mergedAt: $0.mergedAt, name: $0.name, mergedIntoID: $0.mergedIntoID)
                }
            return (snapshots, [:])
        case .documentType:
            let snapshots = MetadataCopies.picks(try context.fetch(FetchDescriptor<DocumentType>()))
                .map {
                    MetadataSnapshot(
                        kind: .documentType, instanceID: $0.instanceID, id: $0.id, createdAt: $0.createdAt,
                        mergedAt: $0.mergedAt, name: $0.name, mergedIntoID: $0.mergedIntoID)
                }
            return (snapshots, [:])
        }
    }

    /// The pick among the records of `type` with this `instanceID` (`MetadataCopies.pick`, pklnx/dokumentum-legacy#331), as the repair
    /// reads copies: the row-state guard captures the same row that the link writes, and the check reads it.
    private static func first(_: Tag.Type, _ instanceID: UUID, in context: ModelContext) throws -> Tag? {
        MetadataCopies.pick(
            try context.fetch(FetchDescriptor<Tag>(predicate: #Predicate { $0.instanceID == instanceID })))
    }

    private static func first(
        _: Correspondent.Type, _ instanceID: UUID, in context: ModelContext
    ) throws -> Correspondent? {
        MetadataCopies.pick(
            try context.fetch(FetchDescriptor<Correspondent>(predicate: #Predicate { $0.instanceID == instanceID })))
    }

    private static func first(
        _: DocumentType.Type, _ instanceID: UUID, in context: ModelContext
    ) throws -> DocumentType? {
        MetadataCopies.pick(
            try context.fetch(FetchDescriptor<DocumentType>(predicate: #Predicate { $0.instanceID == instanceID })))
    }

    /// Of archive records sharing an `instanceID`, the one with the oldest `createdAt` (the format's rule for
    /// copies); on a tie the first in the file. In the file's order.
    static func oldest<Record>(
        _ records: [Record], _ instanceID: KeyPath<Record, UUID>, _ createdAt: KeyPath<Record, Date>
    ) -> [Record] {
        ArchiveExporter.oldestPerInstance(
            records, instanceID: { $0[keyPath: instanceID] }, createdAt: { $0[keyPath: createdAt] })
    }

    // MARK: - Files

    /// Runs `body` with the coordinated URL of a read at `url` (iCloud Drive: a file that is not downloaded yet is
    /// downloaded first, which can take long); throws the coordinator's error or the body's.
    static func coordinatedRead<T, Failure: Error>(
        at url: URL, _ body: (URL) throws(Failure) -> T
    ) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, any Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) {
            coordinated in
            do {
                result = .success(try body(coordinated))
            } catch {
                result = .failure(error)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    private static func label(of error: any Error) -> String {
        switch error {
        case ArchiveIntegrity.Refusal.incomplete: "incomplete"
        case ArchiveIntegrity.Refusal.notAnArchive: "not an archive"
        case ArchiveIntegrity.Refusal.newerVersion: "newer version"
        case ArchiveIntegrity.Refusal.unreadable: "unreadable"
        default: Log.code(of: error)
        }
    }

    private static func label(of end: ArchiveImportReport.End) -> String {
        switch end {
        case .finished: "finished"
        case .cancelled: "cancelled"
        case .failed: "failed"
        case .noRoom: "no room"
        }
    }
}
