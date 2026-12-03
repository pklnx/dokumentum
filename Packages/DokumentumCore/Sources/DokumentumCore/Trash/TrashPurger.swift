import DokumentumKit
import Foundation
import SwiftData

/// What one purge run did. Counts only: the log never names a title or an `instanceID`.
public struct TrashPurgeReport: Sendable, Equatable {
    /// Trashed documents the plan read.
    public var trashed = 0
    /// Of those, the ones the plan found due.
    public var due = 0
    /// Documents deleted, with their linked file, thumbnail and text.
    public var deleted = 0
    /// Due documents whose row changed between the plan and the re-check (restored, trashed again, edited): kept in
    /// this run, planned again by the next.
    public var skippedAsChanged = 0
    /// Due documents that were gone at the re-check (Empty Trash, the other device's purge).
    public var gone = 0
    /// Documents past their purge time that the mode keeps (`.importGate` without a late enough import, `.never`).
    public var waiting = 0
    /// Saves made: one per batch that deleted something.
    public var saves = 0
    /// Batches whose save failed: rolled back, retried by the next run.
    public var failedBatches = 0
    /// The earliest purge time still ahead (`TrashPurgePlan.nextWake`).
    public var nextWake: Date?

    public init() {}
}

/// Runs the purge; `TrashPurger` in the app, a stub in the scheduler's tests.
public protocol TrashPurging: Sendable {
    func run(mode: TrashPurgeMode, lastImportStart: Date?) async -> TrashPurgeReport?
}

/// The automatic purge of expired trash (pklnx/dokumentum-legacy#16, part 1b; plan §1, "The purge itself"): a background writer like the
/// repair, off the main actor. Each run, in `TrashPurge.perform`:
/// 1. reads the trashed documents' rows (no blob table: `TrashPurgeSQLTests`), each with its `persistentModelID`,
///    updates this device's sightings and plans with Kit's rule (`TrashPurgeRules`);
/// 2. for each batch of at most 50 due rows, in **one synchronous step with nothing awaited** (B4): fetches each row
///    by its `persistentModelID` in a fresh context, captures a `RowState.DocumentRow` from that exact object and
///    compares it with what the plan read. A row that changed in any field is skipped in this run; one that is gone is
///    skipped. It deletes exactly the unchanged objects and saves once. The cascade takes the linked file, thumbnail
///    and text; one not linked at that moment stays as an orphan the repair counts, as with Empty Trash;
/// 3. writes the sightings, and returns the report.
///
/// **Copies sharing an `instanceID`** (B2): each row is planned, re-checked and deleted by its own
/// `persistentModelID`, never through `RowState.read` (which keeps the pick, pklnx/dokumentum-legacy#339) and never by `instanceID`.
///
/// **Idempotent:** a second run finds nothing due and saves nothing. A failed save rolls its batch back, keeps the
/// sightings and logs the code; the next run retries.
///
/// **The residual in one store** (B4, probes P1 and P6): a save of another context that commits between the re-check
/// and this save is lost in that row: the document is deleted. In the purge that save can only be an import newer
/// than the gate's (so made after the cutoff, or exported outside the grace), a local restore (refused: the document
/// has expired) or a repair `touch()`. `TrashPurgeRaceTests` pins it.
public actor TrashPurger: TrashPurging {
    private let container: ModelContainer
    private let sightings: TrashSightings
    private let retention: TrashRetention
    private let now: @Sendable () -> Date
    private let hooks: TrashPurge.Hooks

    /// - Parameters:
    ///   - sightings: this device's sightings; the standard defaults in the app.
    ///   - retention: the rule (`TrashRetention.standard`; Debug's `-TrashRetentionMinutes` passes the interval
    ///     form).
    public init(
        container: ModelContainer, sightings: TrashSightings = TrashSightings(),
        retention: TrashRetention = .standard, now: @escaping @Sendable () -> Date = { Date() },
        hooks: TrashPurge.Hooks = .init()
    ) {
        self.container = container
        self.sightings = sightings
        self.retention = retention
        self.now = now
        self.hooks = hooks
    }

    /// One run; `nil` if the plan's read failed (logged).
    @discardableResult
    public func run(mode: TrashPurgeMode, lastImportStart: Date?) -> TrashPurgeReport? {
        do {
            let report = try TrashPurge.perform(
                in: container, now: now(), mode: mode, lastImportStart: lastImportStart, retention: retention,
                sightings: sightings, hooks: hooks)
            Log.store.notice(
                """
                Trash purge (\(mode.rawValue, privacy: .public)): trashed \(report.trashed, privacy: .public), due \
                \(report.due, privacy: .public), deleted \(report.deleted, privacy: .public), skipped as changed \
                \(report.skippedAsChanged, privacy: .public), gone \(report.gone, privacy: .public), waiting \
                \(report.waiting, privacy: .public), saves \(report.saves, privacy: .public), failed batches \
                \(report.failedBatches, privacy: .public)
                """)
            return report
        } catch {
            Log.store.error("Trash purge failed: \(Log.code(of: error), privacy: .public)")
            return nil
        }
    }
}

/// The purge's steps, synchronous, so a test records its SQL on its own thread (`TrashPurgeSQLTests`) and drives the
/// seams from a hook.
public enum TrashPurge {
    /// Test seams; empty in the app. Each runs synchronously inside the run, on its thread.
    public struct Hooks: Sendable {
        /// Before a batch's re-check reads its rows, with the batch.
        public var beforeRecheck: (@Sendable ([PersistentIdentifier]) -> Void)?
        /// After the re-check, before the delete context fetches the rows that passed it, with those rows.
        public var beforeDeleteFetch: (@Sendable ([PersistentIdentifier]) -> Void)?
        /// After the re-check, before the delete and the save, with the rows about to be deleted.
        public var beforeSave: (@Sendable ([PersistentIdentifier]) -> Void)?
        /// Saves a batch in place of `context.save()` (a test fails it).
        public var save: (@Sendable (ModelContext) throws -> Void)?

        public init(
            beforeRecheck: (@Sendable ([PersistentIdentifier]) -> Void)? = nil,
            beforeDeleteFetch: (@Sendable ([PersistentIdentifier]) -> Void)? = nil,
            beforeSave: (@Sendable ([PersistentIdentifier]) -> Void)? = nil,
            save: (@Sendable (ModelContext) throws -> Void)? = nil
        ) {
            self.beforeRecheck = beforeRecheck
            self.beforeDeleteFetch = beforeDeleteFetch
            self.beforeSave = beforeSave
            self.save = save
        }
    }

    /// One run on `container` at `now`. Throws only when the plan's read fails; a failed batch is counted in
    /// `failedBatches`.
    public static func perform(
        in container: ModelContainer, now: Date, mode: TrashPurgeMode, lastImportStart: Date?,
        retention: TrashRetention, sightings: TrashSightings, hooks: Hooks = .init()
    ) throws -> TrashPurgeReport {
        let planned = try readTrashed(in: container)
        let plan = TrashPurgeRules.plan(
            rows: planned.rows, sightings: sightings.all, now: now, mode: mode, lastImportStart: lastImportStart,
            retention: retention)
        var report = TrashPurgeReport()
        report.trashed = planned.rows.count
        report.due = plan.due.count
        report.waiting = plan.waiting
        report.nextWake = plan.nextWake
        for batch in plan.batches {
            do {
                try purge(batch, planned: planned.states, in: container, hooks: hooks, report: &report)
            } catch {
                report.failedBatches += 1
                Log.store.error("Trash purge batch not saved: \(Log.code(of: error), privacy: .public)")
            }
        }
        sightings.replace(with: plan.sightings)
        return report
    }

    /// The trashed documents as the plan reads them: each with its `persistentModelID` and its whole row, with its
    /// metadata but never `file`, `thumbnail` or `text` (the links are read by identifier, without the blob).
    static func readTrashed(in container: ModelContainer) throws -> (
        rows: [TrashPurgeRow<PersistentIdentifier>], states: [PersistentIdentifier: RowState]
    ) {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.deletedAt != nil })
        descriptor.relationshipKeyPathsForPrefetching = [\.correspondent, \.documentType, \.tags]
        var rows: [TrashPurgeRow<PersistentIdentifier>] = []
        var states: [PersistentIdentifier: RowState] = [:]
        for document in try context.fetch(descriptor) {
            guard let deletedAt = document.deletedAt else { continue }
            let id = document.persistentModelID
            rows.append(TrashPurgeRow(key: id, instanceID: document.instanceID, deletedAt: deletedAt))
            states[id] = RowState.capture(document)
        }
        return (rows, states)
    }

    /// One batch, in one synchronous step: the re-check of each row by its `persistentModelID` in a fresh context,
    /// the delete of exactly the unchanged objects, one save. Nothing is awaited between the re-check and the save.
    ///
    /// **The delete runs in a second fresh context** that fetches the unchanged rows again by their identifiers, with
    /// their file, thumbnail and text rows loaded (their external data is not read), and checks `deletedAt` and
    /// `modifiedAt` once more. Measured on this part: when another save deletes the same document and its blobs
    /// between this context's delete and its save (the other device's purge arriving, a second purger), SwiftData
    /// traps at the save on a cascaded blob that the context still held as an unloaded fault ("backing data could no
    /// longer be found"), also on the faults the re-check's capture creates. With the blob rows loaded, the save
    /// succeeds and the document is deleted once (`TrashPurgerTests.twoPurgersAtOnceDeleteEachDocumentOnce`).
    private static func purge(
        _ batch: [PersistentIdentifier], planned: [PersistentIdentifier: RowState], in container: ModelContainer,
        hooks: Hooks, report: inout TrashPurgeReport
    ) throws {
        hooks.beforeRecheck?(batch)
        let recheck = ModelContext(container)
        recheck.autosaveEnabled = false
        var unchanged: [(PersistentIdentifier, RowState.DocumentRow)] = []
        for id in batch {
            guard let document = try fetch(id, in: recheck) else {
                report.gone += 1
                continue
            }
            guard document.deletedAt != nil, case .document(let row)? = planned[id],
                RowState.capture(document) == .document(row)
            else {
                report.skippedAsChanged += 1
                continue
            }
            unchanged.append((id, row))
        }
        guard !unchanged.isEmpty else { return }
        hooks.beforeDeleteFetch?(unchanged.map(\.0))
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var deleting: [Document] = []
        for (id, row) in unchanged {
            var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.persistentModelID == id })
            descriptor.fetchLimit = 1
            descriptor.relationshipKeyPathsForPrefetching = [\.file, \.thumbnail, \.text]
            guard let document = try context.fetch(descriptor).first else {
                report.gone += 1
                continue
            }
            guard document.deletedAt == row.deletedAt, document.modifiedAt == row.modifiedAt else {
                report.skippedAsChanged += 1
                continue
            }
            deleting.append(document)
        }
        guard !deleting.isEmpty else { return }
        for document in deleting { context.delete(document) }
        hooks.beforeSave?(deleting.map(\.persistentModelID))
        do {
            if let save = hooks.save { try save(context) } else { try context.save() }
        } catch {
            context.rollback()
            throw error
        }
        report.saves += 1
        report.deleted += deleting.count
    }

    /// One document by its identifier, its metadata prefetched for a whole-row capture.
    private static func fetch(_ id: PersistentIdentifier, in context: ModelContext) throws -> Document? {
        var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.persistentModelID == id })
        descriptor.fetchLimit = 1
        descriptor.relationshipKeyPathsForPrefetching = [\.correspondent, \.documentType, \.tags]
        return try context.fetch(descriptor).first
    }
}
