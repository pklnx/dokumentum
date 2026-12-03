import DokumentumKit
import Foundation
import SwiftData

/// Why pass 6 held a group it was allowed to delete from: the next run plans it again.
public enum DedupeHold: String, Sendable, CaseIterable {
    /// A row of the group changed, went or arrived between the plan's read and the save, or a record the delete writes
    /// as an inverse (a loser's correspondent, type or tag) changed (G-cas).
    case changed
    /// The keeper's bytes are not there (N19, N2): its file holds no data or not `fileSize` bytes, or its text is empty
    /// while a loser's is not. Counted with the planner's `incomplete` groups.
    case incomplete
}

/// What pass 6 did in one run (#32, part 3b, pklnx/dokumentum-legacy#362; plan rev 4 on #38, 1.5). Counts and keys only; the log never names
/// a title or an `instanceID`.
public struct DedupeReport: Sendable, Equatable {
    /// Whether the pass ran: passes 1 to 5 applied nothing, none failed and none met another save (G-state).
    public var ran = false
    /// The mode the settle decided with (`DedupeGate.effectiveMode`): under `.never` the groups in `counts.settling` are
    /// held by the mode, and the count never runs down; under `.importGate` they wait for the settle (pklnx/dokumentum-legacy#363, N4 of the
    /// second review of pklnx/dokumentum-legacy#367).
    public var mode: TrashPurgeMode = .never
    /// The deletes that were saved, in the plan's order. Each group's deletes are here all together or not at all.
    public var applied: [DedupeOperation<DedupeKey>] = []
    /// The groups held in this run, by reason (group `id`s).
    public var held: [DedupeHold: Set<UUID>] = [:]
    /// The planner's deferrals, with the groups held as `incomplete` added, and `settling` from the settle.
    public var counts = DedupeCounts()
    /// Saves made: one per batch of at most `DedupePass.groupsPerSave` groups that deleted something.
    public var saves = 0
    /// Batches whose save failed (rolled back, logged); the next run plans them again.
    public var failedBatches = 0
    /// Whether the pass stopped early (the repair's hook threw): the run reports `.dedupe` in `failed`, and the batches
    /// saved before it stay in `applied` and `saves`.
    public var failed = false

    public init() {}

    /// The saved deletes as a plan, for `DedupeInvariants`.
    public var plan: DedupePlan<DedupeKey> { DedupePlan(applied) }

    /// Groups held for `reason`.
    public func heldCount(_ reason: DedupeHold) -> Int { held[reason]?.count ?? 0 }
}

/// Pass 6 of the repair, the dedupe (#32, part 3b, pklnx/dokumentum-legacy#362; plan rev 4 on #38, 1.3 and 1.4). It plans with Kit's
/// `DedupePlanner` on every document row of the run's planning read (`RepairStore.read`), lets the settle
/// (`DedupeSettle`, with the gate's mode) release whole groups, and deletes their losers. **A group's deletes are applied
/// all together or not at all**: rule 4c judges them together, so applying only some could change what a reader shows.
/// Nothing is written to a keeper or to any other surviving row.
///
/// **The sightings** (`DedupeSightings`, part 3c, pklnx/dokumentum-legacy#363) are read before the settle and written right after it, in one
/// write and before any delete, so a run that ends early (a crash in the bytes step's window, a failed batch) keeps them.
/// Without a sightings store (`nil`: a test run, an in-memory store, a `-UITest*` launch) every run is a first sighting,
/// so `.importGate` with a settle above zero releases nothing. The app's gate comes from `DedupeLaunch`.
///
/// **What every check compares.** A row is the same when its `RowState.capture` (every field the row stores, the links
/// by identifier) **and** its `DedupeSnapshot` (every input of the planner, `hasDanglingReference` included, which a
/// row state cannot see: a reference that became a tombstone leaves the row unchanged) equal the planning read's. So the
/// applier never deletes what the planner would not plan on the state it checked (second review of pklnx/dokumentum-legacy#380, B1).
///
/// **Each batch** (at most `groupsPerSave` groups, one save), in one synchronous step with nothing awaited:
/// 1. **The re-check (G-cas)**, in a fresh context with the blobs as faults: every row of each group is fetched again by
///    the group's `id`. The set of `persistentModelID`s and each row must equal the plan's read: a new row, a missing row
///    or any changed field holds the whole group. 4c reads the siblings and the rows shown for the keepers'
///    `instanceID`, so all of them are compared, not only the loser and its keeper. The records a delete writes only as
///    an inverse (each loser's correspondent, type and tags; probe N10 (a) on pklnx/dokumentum-legacy#362: they are not in `changedModelsArray`
///    before the save, they show only in `didSave`) are captured here, by `persistentModelID`.
/// 2. **The delete context**, a second fresh context: every row of the group again by `id`, **with `file`, `thumbnail`
///    and `text` loaded** (probe N10 and the purge's measurement: a context that holds a cascaded blob as an unloaded
///    fault traps at the save when another save deleted it, "backing data could no longer be found"; with the blob rows
///    loaded, two deletes of one row both save and the row goes once). The rows are compared with the plan once more.
///    The keeper's PDF data is never read in this context.
/// 3. **The bytes (N19, N2)**, one group at a time in a context of its own and an `autoreleasepool`, so one group's data
///    is loaded at a time: each keeper's file is fetched by the identifier the delete context holds, and its `pdfData`
///    is read at once; it must not be empty and must hold exactly the keeper's `fileSize` bytes; the keeper's text must
///    not be empty when a loser's is not. Otherwise the group is held as `incomplete`.
/// 4. **The last check**, right before the save, in a fresh context: the groups and the inverse records once more. Then
///    the losers are deleted and the batch saves once. The cascade takes each loser's file, thumbnail and text.
///
/// **The window that remains** (as the purge names its own): an import of a new row, or an edit of a loser, a keeper, a
/// sibling or an inverse record, that commits between the last check's read and the save. An edit of a loser in it is
/// deleted with the loser, with no error. A purge that deletes the keeper in it gives no trap and no error (probe N10
/// (c)): the loser goes, and the document leaves the Trash, as the purge of the keeper would have done anyway. Not seen
/// by any check: a save that changes the keeper's file record alone (its data, not the row's link or `fileSize`) after
/// the bytes step. No code writes such a save today: the processing queue writes a linked file's data only under a
/// claim, which changes the row; a sync import that replaced the file's data alone would be the case.
///
/// **The crash window of the bytes step** (first review of pklnx/dokumentum-legacy#380, B1). A PDF above SwiftData's external-storage
/// threshold lives in a file of its own. When another save deletes the keeper between the bytes step's fetch of its file
/// record and the read of `pdfData`, the read raises an uncaught `NSInternalInconsistencyException` ("External data
/// reference can't find underlying file"), which ends the process (`DedupeProbeTests`, the large-file case). The step
/// fetches the file record and reads its data at once, so the window is one fetch; every reader of a PDF
/// (`DocumentFileLoader`, the exporter, the processing queue) has the same window. Named, not closed: Swift cannot catch
/// the exception, and no SwiftData read gives the data's size without the data.
///
/// **Copies** are addressed by `persistentModelID` and by the group's `id`, never by `instanceID` (`RowRecords` keeps the
/// first copy of an `instanceID` and would meet another row).
enum DedupePass {
    /// G-batch: at most this many groups per save.
    static let groupsPerSave = 50

    /// Test seams; empty in the app. Each runs synchronously inside the run, on its thread.
    struct Hooks: Sendable {
        /// After the re-check, before the delete context fetches the groups, with the groups that passed.
        var beforeDeleteFetch: (@Sendable ([UUID]) -> Void)?
        /// After the delete context read the groups, before the bytes step, with the groups about to be read.
        var beforeBytes: (@Sendable ([UUID]) -> Void)?
        /// After the bytes step, before the last check, with the groups about to be checked.
        var beforeLastCheck: (@Sendable ([UUID]) -> Void)?
        /// After the last check, before the delete and the save, with the losers about to be deleted: the window.
        var beforeSave: (@Sendable ([PersistentIdentifier]) -> Void)?
        /// Saves a batch in place of `context.save()` (a test fails it).
        var save: (@Sendable (ModelContext) throws -> Void)?

        init(
            beforeDeleteFetch: (@Sendable ([UUID]) -> Void)? = nil,
            beforeBytes: (@Sendable ([UUID]) -> Void)? = nil,
            beforeLastCheck: (@Sendable ([UUID]) -> Void)? = nil,
            beforeSave: (@Sendable ([PersistentIdentifier]) -> Void)? = nil,
            save: (@Sendable (ModelContext) throws -> Void)? = nil
        ) {
            self.beforeDeleteFetch = beforeDeleteFetch
            self.beforeBytes = beforeBytes
            self.beforeLastCheck = beforeLastCheck
            self.beforeSave = beforeSave
            self.save = save
        }
    }

    /// The pass on `rows` (the run's planning read). `beforeCheck` runs before each batch's re-check (the repair's hook,
    /// with `.dedupe`). A failed read or save of a batch is counted in `failedBatches`; a throw from `beforeCheck` ends the
    /// pass with `failed` set, and the report keeps what the batches before it saved.
    static func perform(
        rows: [DedupeRow], gate: DedupeGate, sightings store: DedupeSightings?, now: Date, in container: ModelContainer,
        hooks: Hooks, beforeCheck: () throws -> Void
    ) -> DedupeReport {
        var report = DedupeReport()
        report.ran = true
        report.mode = gate.effectiveMode
        let outcome = DedupePlanner.plan(rows.map(\.snapshot))
        let rowsByGroup = Dictionary(grouping: rows, by: \.group)
        let groupOf = Dictionary(rows.map { ($0.key, $0.group) }, uniquingKeysWith: { first, _ in first })
        var order: [UUID] = []
        var operations: [UUID: [DedupeOperation<DedupeKey>]] = [:]
        for operation in outcome.plan.operations {
            guard let group = groupOf[operation.loser] else { continue }
            if operations[group] == nil { order.append(group) }
            operations[group, default: []].append(operation)
        }
        let groups = order.map { id in
            let group = rowsByGroup[id] ?? []
            return DedupeSettleGroup(
                id: id,
                fingerprint: DedupeStore.fingerprint(
                    rows: group.map(\.snapshot), operations: operations[id] ?? [],
                    links: DedupeStore.links(of: group)))
        }
        let settled = DedupeSettle.plan(
            groups: groups, sightings: store?.all ?? [:], mode: gate.effectiveMode, now: now,
            lastImportStart: gate.lastImportStart, settle: gate.settle)
        store?.replace(with: settled.sightings)

        var batch: [UUID] = []
        func flush() throws {
            guard !batch.isEmpty else { return }
            defer { batch = [] }
            try beforeCheck()
            do {
                try apply(
                    batch, planned: rowsByGroup, operations: operations, in: container, hooks: hooks, report: &report)
            } catch {
                report.failedBatches += 1
                Log.repair.error("Dedupe batch not saved: \(Log.code(of: error), privacy: .public)")
            }
        }
        do {
            for id in settled.released {
                batch.append(id)
                if batch.count == groupsPerSave { try flush() }
            }
            try flush()
        } catch {
            // The batches saved before it stay in the report (first review of pklnx/dokumentum-legacy#380, N6).
            report.failed = true
            Log.repair.error("Dedupe pass stopped: \(Log.code(of: error), privacy: .public)")
        }

        var deferrals = outcome.deferrals
        deferrals[.incomplete, default: []].formUnion(report.held[.incomplete] ?? [])
        report.counts = DedupeCounts(deferrals)
        report.counts.settling = settled.settling
        return report
    }

    /// One batch, in one synchronous step: the re-check, the delete context, the bytes, the last check, the delete and
    /// one save.
    private static func apply(
        _ batch: [UUID], planned: [UUID: [DedupeRow]], operations: [UUID: [DedupeOperation<DedupeKey>]],
        in container: ModelContainer, hooks: Hooks, report: inout DedupeReport
    ) throws {
        func hold(_ group: UUID, _ reason: DedupeHold) { report.held[reason, default: []].insert(group) }
        func losers(of group: UUID) -> Set<DedupeKey> { Set((operations[group] ?? []).map(\.loser)) }

        // 1. The re-check (G-cas), blobs as faults; the inverse records of the losers, by `persistentModelID`.
        let recheck = ModelContext(container)
        recheck.autosaveEnabled = false
        var passed: [UUID] = []
        var inverse: [UUID: [InverseKey: RowState]] = [:]
        for group in batch {
            let fetched = try fetchGroup(group, in: recheck, loadingBlobs: false)
            guard matches(fetched, planned[group] ?? []) else {
                hold(group, .changed)
                continue
            }
            let deleted = losers(of: group)
            inverse[group] = InverseKey.capture(fetched.filter { deleted.contains(DedupeKey($0.persistentModelID)) })
            passed.append(group)
        }
        guard !passed.isEmpty else { return }

        // 2. The delete context: the groups again, with every blob row loaded.
        hooks.beforeDeleteFetch?(passed)
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var deleting: [UUID: [Document]] = [:]
        var keeperFiles: [UUID: [(keeper: DedupeKey, file: PersistentIdentifier?)]] = [:]
        for group in passed {
            let fetched = try fetchGroup(group, in: context, loadingBlobs: true)
            guard matches(fetched, planned[group] ?? []) else {
                hold(group, .changed)
                continue
            }
            let deleted = losers(of: group)
            deleting[group] = fetched.filter { deleted.contains(DedupeKey($0.persistentModelID)) }
            let byKey = Dictionary(
                fetched.map { (DedupeKey($0.persistentModelID), $0) }, uniquingKeysWith: { first, _ in first })
            keeperFiles[group] = (operations[group] ?? []).map {
                ($0.keeper, byKey[$0.keeper]?.file?.persistentModelID)
            }
        }

        // 3. The bytes, one group at a time.
        let reading = passed.filter { deleting[$0] != nil }
        hooks.beforeBytes?(reading)
        for group in reading {
            let bytes = try autoreleasepool {
                try keeperBytes(
                    operations[group] ?? [], files: keeperFiles[group] ?? [], planned: planned[group] ?? [],
                    deleting: deleting[group] ?? [], in: container)
            }
            if let reason = bytes {
                hold(group, reason)
                deleting[group] = nil
            }
        }

        // 4. The last check, right before the save: the groups and their inverse records once more.
        let checking = reading.filter { deleting[$0] != nil }
        guard !checking.isEmpty else { return }
        hooks.beforeLastCheck?(checking)
        let last = ModelContext(container)
        last.autosaveEnabled = false
        for group in checking {
            let fetched = try fetchGroup(group, in: last, loadingBlobs: false)
            let records = inverse[group] ?? [:]
            guard matches(fetched, planned[group] ?? []), try InverseKey.read(records.keys, in: last) == records
            else {
                hold(group, .changed)
                deleting[group] = nil
                continue
            }
        }
        let going = checking.filter { deleting[$0] != nil }
        guard !going.isEmpty else { return }
        let documents = going.flatMap { deleting[$0] ?? [] }
        hooks.beforeSave?(documents.map(\.persistentModelID))
        for document in documents { context.delete(document) }
        do {
            if let save = hooks.save { try save(context) } else { try context.save() }
        } catch {
            context.rollback()
            throw error
        }
        report.saves += 1
        report.applied += going.flatMap { operations[$0] ?? [] }
    }

    /// Every row of one group, by its `id`, with the metadata a row state and a snapshot read; with the blob rows when
    /// `loadingBlobs`.
    private static func fetchGroup(_ group: UUID, in context: ModelContext, loadingBlobs: Bool) throws -> [Document] {
        var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.id == group })
        descriptor.relationshipKeyPathsForPrefetching =
            loadingBlobs
            ? [\.correspondent, \.documentType, \.tags, \.file, \.thumbnail, \.text]
            : [\.correspondent, \.documentType, \.tags]
        return try context.fetch(descriptor)
    }

    /// Whether `fetched` are exactly the planned rows (by `persistentModelID`), each with exactly the planned row state
    /// and the planned snapshot (every input of the planner).
    static func matches(_ fetched: [Document], _ planned: [DedupeRow]) -> Bool {
        let expected = Dictionary(planned.map { ($0.key.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard fetched.count == expected.count, Set(fetched.map(\.persistentModelID)) == Set(expected.keys) else {
            return false
        }
        return fetched.allSatisfy { document in
            guard let row = expected[document.persistentModelID] else { return false }
            return row.state == RowState.capture(document) && row.snapshot == DedupeStore.snapshot(of: document)
        }
    }

    /// N19 and N2: each keeper's file (by the identifier the delete context read) holds data, exactly `fileSize` bytes
    /// of the planned row, and the keeper's text is not empty when the loser's is not. Read in a context of its own, the
    /// data right after its record's fetch; dropped with the context. `nil` when the bytes are there; `.incomplete` when
    /// they are not; `.changed` when the keeper or its file record is gone since the delete context read them (another
    /// save deleted the keeper: the group changed, its bytes did not go missing; carried over from the second review of
    /// pklnx/dokumentum-legacy#380 for 3c).
    private static func keeperBytes(
        _ operations: [DedupeOperation<DedupeKey>], files: [(keeper: DedupeKey, file: PersistentIdentifier?)],
        planned: [DedupeRow], deleting: [Document], in container: ModelContainer
    ) throws -> DedupeHold? {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let snapshots = Dictionary(planned.map { ($0.key, $0.snapshot) }, uniquingKeysWith: { first, _ in first })
        let losers = Dictionary(
            deleting.map { (DedupeKey($0.persistentModelID), $0) }, uniquingKeysWith: { first, _ in first })
        let fileOf = Dictionary(files.map { ($0.keeper, $0.file) }, uniquingKeysWith: { first, _ in first })
        func text(of key: DedupeKey) throws -> String {
            let id = key.id
            var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.persistentModelID == id })
            descriptor.fetchLimit = 1
            descriptor.relationshipKeyPathsForPrefetching = [\.text]
            return try context.fetch(descriptor).first?.text?.extractedText ?? ""
        }
        func exists(_ key: DedupeKey) throws -> Bool {
            let id = key.id
            var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.persistentModelID == id })
            descriptor.fetchLimit = 1
            return try context.fetchCount(descriptor) > 0
        }
        for operation in operations {
            guard let keeper = snapshots[operation.keeper] else { return .incomplete }
            guard let fileID = fileOf[operation.keeper] ?? nil else {
                return try exists(operation.keeper) ? .incomplete : .changed
            }
            var descriptor = FetchDescriptor<DocumentFile>(predicate: #Predicate { $0.persistentModelID == fileID })
            descriptor.fetchLimit = 1
            // The record the delete context held is gone: the keeper was deleted (the cascade) or its file replaced.
            guard let file = try context.fetch(descriptor).first else { return .changed }
            let bytes = file.pdfData?.count ?? 0
            guard bytes > 0, bytes == keeper.fileSize else { return .incomplete }
            // The loser's text was loaded by the delete context; a text is no external data.
            let loserText = losers[operation.loser]?.text?.extractedText ?? ""
            if !loserText.isEmpty, try text(of: operation.keeper).isEmpty {
                return try exists(operation.keeper) ? .incomplete : .changed
            }
        }
        return nil
    }
}

/// A record a document delete writes only as an inverse (probe N10 (a)): a loser's correspondent, document type or
/// tag, by `persistentModelID`.
struct InverseKey: Hashable {
    enum Entity: Hashable { case correspondent, documentType, tag }

    let entity: Entity
    let id: PersistentIdentifier

    /// The inverse records of `documents`, with their row states.
    static func capture(_ documents: [Document]) -> [InverseKey: RowState] {
        var states: [InverseKey: RowState] = [:]
        for document in documents {
            if let record = document.correspondent {
                states[InverseKey(entity: .correspondent, id: record.persistentModelID)] = RowState.capture(record)
            }
            if let record = document.documentType {
                states[InverseKey(entity: .documentType, id: record.persistentModelID)] = RowState.capture(record)
            }
            for tag in document.tags ?? [] {
                states[InverseKey(entity: .tag, id: tag.persistentModelID)] = RowState.capture(tag)
            }
        }
        return states
    }

    /// The current states of `keys`, read in `context`; a record that is gone is absent.
    static func read(_ keys: some Collection<InverseKey>, in context: ModelContext) throws -> [InverseKey: RowState] {
        var states: [InverseKey: RowState] = [:]
        for key in keys {
            let id = key.id
            switch key.entity {
            case .correspondent:
                var descriptor = FetchDescriptor<Correspondent>(predicate: #Predicate { $0.persistentModelID == id })
                descriptor.fetchLimit = 1
                if let record = try context.fetch(descriptor).first { states[key] = RowState.capture(record) }
            case .documentType:
                var descriptor = FetchDescriptor<DocumentType>(predicate: #Predicate { $0.persistentModelID == id })
                descriptor.fetchLimit = 1
                if let record = try context.fetch(descriptor).first { states[key] = RowState.capture(record) }
            case .tag:
                var descriptor = FetchDescriptor<Tag>(predicate: #Predicate { $0.persistentModelID == id })
                descriptor.fetchLimit = 1
                descriptor.relationshipKeyPathsForPrefetching = [\.parent]
                if let record = try context.fetch(descriptor).first { states[key] = RowState.capture(record) }
            }
        }
        return states
    }
}
