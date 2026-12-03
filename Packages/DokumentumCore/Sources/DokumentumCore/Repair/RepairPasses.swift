import DokumentumKit
import Foundation
import SwiftData

/// The passes of one repair run, in their order (plan of pklnx/dokumentum-legacy#2, "Repair passes").
public enum RepairPass: String, Sendable, CaseIterable {
    /// 1: references to tombstones go to the chain's live end.
    case repoint
    /// 2: live metadata of the same name merges; the loser becomes a tombstone.
    case merge
    /// 3: every tag cycle loses its oldest member's parent.
    case cycles
    /// 4: unlinked blobs are linked to their document.
    case relink
    /// 5: a loop's minimum, or a tombstone whose chain end stayed missing, is revived.
    case revive
    /// 6: copies of one document (rows that share an `id`) are reduced, when the gate lets a group go (pklnx/dokumentum-legacy#362,
    /// `DedupePass`). Its result is `RepairReport.dedupe`, not a `PassResult`.
    case dedupe
}

/// What one run did: per pass the operations it applied and those it skipped because their precondition no
/// longer held or another save changed its rows (I6; the next run plans them again), the passes that failed, and
/// the counts of what nothing acts on.
public struct RepairReport: Sendable, Equatable {
    public struct PassResult: Sendable, Equatable {
        public var pass: RepairPass
        public var applied: [RepairOperation]
        public var skipped: [RepairOperation]
        /// Another save changed a row this pass was about to write, or a record its operations name, after the
        /// pass read it: the pass wrote nothing, and its operations are in `skipped`.
        public var metAnotherSave = false
    }

    /// In the order they ran; passes 2 and 3 repeat while one of them changes something.
    public var passes: [PassResult] = []
    /// Passes that threw (logged): the run went on with the next pass, and the next run tries again.
    public var failed: [RepairPass] = []
    /// Orphans, documents with two blobs of one kind, `id` groups and tombstones, after the run.
    public var counts = RepairCounts()
    /// The copies of tags, correspondents and types sharing an `instanceID` (pklnx/dokumentum-legacy#331), on the planning read: groups,
    /// tied ones (no unique pick) and differing ones (a conflict: copies that differ in a compared field). Counted,
    /// never resolved: no copy is deleted, overwritten or re-pointed because of a difference.
    public var metadataCopies = MetadataCopies.Counts()
    /// How often the run saved: once per pass that applied something, never otherwise (I7). Pass 6's saves (one per
    /// batch that deleted something) are counted here too.
    public var saves = 0
    /// What pass 6, the dedupe, did (`DedupePass`); `ran` is false when an earlier pass applied something, failed or
    /// met another save (G-state).
    public var dedupe = DedupeReport()
    /// The unlinked blobs pass 4 could link but that wait for the settle (`RelinkSettle`, pklnx/dokumentum-legacy#408): 0 on a store that does
    /// not sync; on the synced file opened locally (`DedupeGate.holdsRelink`, pklnx/dokumentum-legacy#416) every one, since nothing is released
    /// there.
    public var relinkWaiting = 0
    /// The blobs pass 4 was allowed to link (`RepairContext.relinkable`; `nil`: every one), for the checks of a run.
    public var relinkable: Set<UUID>?

    public init() {}

    /// Every applied operation in order: the plan the run carried out, for `RepairInvariants`.
    public var plan: RepairPlan { RepairPlan(passes.flatMap(\.applied)) }
    public var skipped: [RepairOperation] { passes.flatMap(\.skipped) }
}

/// One repair run on a store: synchronous, so a test can record its SQL on one thread (`RepairSQLTests`);
/// the app runs it through `RepairRunner`, off the main actor.
///
/// It reads the light snapshot once (`RepairStore`) and plans each pass on it with `RepairPlanner`, carrying the
/// changes forward. A pass with a non-empty plan runs in one transaction, on one principle: **the repair never
/// writes over a row state it has not read; it checks that last, and it never writes to undo.**
/// 1. A new context reads only what the plan touches (`RepairStore.touched(by:in:)`), and `RepairPlan.apply` on
///    that read decides which operations still apply; its preconditions are I6's compare-and-set (the reference
///    still holds the planned value, source and target are present and as live as planned, …). Only those change
///    the records (`MergeApplier`); a skipped one is planned again by the next run.
/// 2. Right before the save, the rows the pass changed (`changedModelsArray`, which includes rows Core Data
///    writes only for an inverse relationship) and the records its operations name are read again in another
///    context (`RowState.read`) and compared with what the pass read, every field. A context writes back the
///    whole row when it saves over a row changed since it read it, so any difference means another save would be
///    overwritten: the pass discards its changes and writes nothing, and the next run (which that save triggers)
///    plans again.
/// 3. Otherwise it saves.
///
/// I6 then holds except for a save to one of those rows that commits between the check's read and the pass's
/// commit: it is overwritten in that row. The window is the check's read plus the save, bounded by the rows the
/// pass writes, not by the archive: measured about 0.06 s for a merge moving 300 documents and 0.24 to 0.40 s for
/// 1,500 (2026-11-07, pklnx/dokumentum-legacy#56; docs/development/sync-repair.md, "Concurrent saves", with the setup and the other residual: records
/// inserted in the window are not re-checked).
///
/// A pass that applies nothing does not save, so a run on repaired data writes nothing and its own save does not
/// start another (I7). A pass that throws is logged and skipped; the run goes on with the next.
///
/// **Pass 6, the dedupe** (`DedupePass`, pklnx/dokumentum-legacy#362), runs last and only if passes 1 to 5 applied nothing, none failed and
/// none met another save (G-state): its plan is made on the same planning read, so the rows it reads must be the
/// rows the run started from. It is the one pass that deletes, and it deletes only what `gate` lets go (`.never`
/// deletes nothing).
public enum RepairRun {
    /// Called after a pass is planned and before its read; tests change the store here (I6), or throw.
    public typealias AfterPlanning = (RepairPass, RepairPlan) throws -> Void
    /// Called after a pass changed its records and before its check; tests save another context's edit here.
    public typealias BeforeCheck = (RepairPass) throws -> Void

    /// - Parameters:
    ///   - gate: what pass 6 may delete (`.never` deletes nothing), and whether pass 4 waits (`gate.relinkMode` is
    ///     `.importGate`: a CloudKit store, pklnx/dokumentum-legacy#408, and the synced file opened locally, where no import counts, pklnx/dokumentum-legacy#416).
    ///   - sightings: the dedupe's and pass 4's sightings of this store (`DedupeSightings`); `nil` keeps none, so every
    ///     run is a first sighting: on `.importGate` nothing is deleted, and where pass 4 waits
    ///     (`gate.relinkMode == .importGate`) nothing is relinked.
    ///
    /// Neither has a default (pklnx/dokumentum-legacy#363, N1 of the reviews of pklnx/dokumentum-legacy#384): every caller says which gate and which sightings it
    /// passes, so none gets `.never` or no sightings unseen.
    public static func perform(
        in container: ModelContainer,
        now: Date,
        hasCompletedImport: Bool,
        dedupe gate: DedupeGate,
        sightings: DedupeSightings?,
        afterPlanning: AfterPlanning = { _, _ in },
        beforeCheck: BeforeCheck = { _ in }
    ) throws -> RepairReport {
        try perform(
            in: container, now: now, hasCompletedImport: hasCompletedImport, dedupe: gate, sightings: sightings,
            dedupeHooks: .init(), afterPlanning: afterPlanning, beforeCheck: beforeCheck)
    }

    /// `perform` with the dedupe's test seams (`DedupePass.Hooks`).
    static func perform(
        in container: ModelContainer,
        now: Date,
        hasCompletedImport: Bool,
        dedupe gate: DedupeGate,
        sightings: DedupeSightings?,
        dedupeHooks: DedupePass.Hooks,
        afterPlanning: AfterPlanning = { _, _ in },
        beforeCheck: BeforeCheck = { _ in }
    ) throws -> RepairReport {
        var report = RepairReport()
        let planning = try RepairStore.read(in: ModelContext(container))
        var state = planning.snapshot
        report.metadataCopies = planning.metadataCopies

        func run(_ pass: RepairPass, _ plan: RepairPlan) -> Bool {
            guard !plan.isEmpty else { return false }
            do {
                try afterPlanning(pass, plan)
                let result = try transaction(plan, in: container, now: now) { try beforeCheck(pass) }
                report.saves += result.saved ? 1 : 0
                if result.saved { state = overlay(state, with: result.snapshot) }
                report.passes.append(
                    .init(
                        pass: pass, applied: result.saved ? result.applied : [],
                        skipped: result.saved ? result.skipped : result.applied + result.skipped,
                        metAnotherSave: result.metAnotherSave))
                return result.saved
            } catch {
                Log.repair.error(
                    "Repair pass \(pass.rawValue, privacy: .public) failed: \(Log.code(of: error), privacy: .public)")
                report.failed.append(pass)
                return false
            }
        }

        _ = run(.repoint, RepairPlanner.repointReferences(in: state))
        // As in `RepairPlanner.plan`: breaking a cycle can make two tags siblings of the same name.
        var changed = true
        while changed {
            let merged = run(.merge, RepairPlanner.mergeSameNames(in: state))
            let broken = run(.cycles, RepairPlanner.breakCycles(in: state))
            changed = merged || broken
        }
        // Pass 4 waits on a store that syncs (pklnx/dokumentum-legacy#408) and on the synced file opened locally (pklnx/dokumentum-legacy#416): `gate.relinkMode`,
        // never `effectiveMode`, since the CloudKit switch is about deletes, and pass 4 relinks on a CloudKit store also
        // while it is off.
        let relink = relinkSettle(on: state, rows: planning.dedupe, gate: gate, sightings: sightings, now: now)
        report.relinkWaiting = relink.waiting
        report.relinkable = relink.relinkable
        _ = run(.relink, RepairPlanner.relinkBlobs(in: state, relinkable: relink.relinkable))
        let context = RepairContext(now: now, hasCompletedImport: hasCompletedImport)
        _ = run(.revive, RepairPlanner.reviveTombstones(in: state, context: context))
        report.counts = RepairPlanner.counts(in: state)
        // G-state: the dedupe plans on the planning read, so only a run whose passes wrote nothing reaches it. "Applied
        // nothing", not "planned nothing" (the plan's rule): a pass whose operations all skipped wrote nothing, and the
        // dedupe re-reads every row of its groups three times (G-cas), so a store that changed under the skip holds the
        // group; requiring "planned nothing" would let one operation that keeps skipping stop the dedupe for good.
        let untouched = report.failed.isEmpty && report.passes.allSatisfy { $0.applied.isEmpty && !$0.metAnotherSave }
        if untouched {
            report.dedupe = DedupePass.perform(
                rows: planning.dedupe, gate: gate, sightings: sightings, now: now, in: container, hooks: dedupeHooks,
                beforeCheck: { try beforeCheck(.dedupe) })
            report.saves += report.dedupe.saves
            if report.dedupe.failed { report.failed.append(.dedupe) }
        }
        return report
    }

    /// Pass 4's wait (pklnx/dokumentum-legacy#408, `RelinkSettle`): where `gate.relinkMode` is `.importGate` (a CloudKit store, and the synced
    /// file opened locally with no import start, pklnx/dokumentum-legacy#416), the candidates of `state` with the SHA-256 of their fingerprints
    /// (the rows of each `id` named by their `DedupeKey`s, from the planning read's every row), decided against the
    /// stored relink sightings, which are then replaced (a write only when they changed). Any other mode links at once
    /// and writes nothing.
    static func relinkSettle(
        on state: RepairSnapshot, rows: [DedupeRow], gate: DedupeGate, sightings: DedupeSightings?, now: Date
    ) -> RelinkSettlePlan {
        guard gate.relinkMode == .importGate else {
            return RelinkSettle.plan(
                candidates: [], sightings: [:], mode: gate.relinkMode, now: now,
                lastImportStart: gate.relinkImportStart, settle: gate.settle)
        }
        let keys = Dictionary(grouping: rows, by: \.group).mapValues { $0.map(\.key.encoded) }
        let candidates = RelinkSettle.candidates(in: state).map { candidate in
            DedupeSettleGroup(
                id: candidate.blob,
                fingerprint: DedupeStore.sha256(
                    RelinkSettle.canonicalText(of: candidate, rows: keys[candidate.documentID] ?? [])))
        }
        let plan = RelinkSettle.plan(
            candidates: candidates, sightings: sightings?.relinkAll ?? [:], mode: gate.relinkMode, now: now,
            lastImportStart: gate.relinkImportStart, settle: gate.settle)
        sightings?.replaceRelink(with: plan.sightings)
        return plan
    }

    private struct Transaction {
        var applied: [RepairOperation] = []
        var skipped: [RepairOperation] = []
        var snapshot = RepairSnapshot()
        var saved = false
        var metAnotherSave = false
    }

    private static func transaction(
        _ plan: RepairPlan, in container: ModelContainer, now: Date, beforeCheck: () throws -> Void
    ) throws -> Transaction {
        let context = ModelContext(container)
        let current = try RepairStore.touched(by: plan, in: context)
        let read = RowState.capture(current.records)
        let application = plan.apply(to: current.snapshot, now: now)
        var result = Transaction(
            applied: application.applied, skipped: application.skipped, snapshot: application.snapshot)
        guard !application.applied.isEmpty else { return result }
        for operation in application.applied {
            try MergeApplier.apply(operation, to: current.records, now: now)
        }
        try beforeCheck()
        let checked = Set(context.changedModelsArray.compactMap(key(of:))).union(named(by: application.applied))
        let stored = try RowState.read(checked, in: container)
        if checked.contains(where: { stored[$0] != read[$0] }) {
            context.rollback()
            result.metAnotherSave = true
            Log.repair.notice("A repair pass met another save of its rows and wrote nothing")
            return result
        }
        try context.save()
        result.saved = true
        return result
    }

    /// The records an operation's precondition reads, whether or not it writes them.
    private static func named(by operations: [RepairOperation]) -> Set<RowKey> {
        func metadata(_ kind: MetadataKind, _ id: UUID) -> RowKey {
            switch kind {
            case .correspondent: RowKey(entity: .correspondent, instanceID: id)
            case .documentType: RowKey(entity: .documentType, instanceID: id)
            case .tag: RowKey(entity: .tag, instanceID: id)
            }
        }
        func kind(of reference: RepairReference) -> MetadataKind {
            switch reference {
            case .correspondent: .correspondent
            case .documentType: .documentType
            case .tag, .parent: .tag
            }
        }
        var keys: Set<RowKey> = []
        for operation in operations {
            switch operation {
            case .repoint(let reference, let from, let to):
                keys.formUnion([metadata(kind(of: reference), from), metadata(kind(of: reference), to)])
                switch reference {
                case .correspondent(let document), .documentType(let document), .tag(let document):
                    keys.insert(RowKey(entity: .document, instanceID: document))
                case .parent(let tag):
                    keys.insert(RowKey(entity: .tag, instanceID: tag))
                }
            case .mergeMetadata(let kind, let loser, let keeper):
                keys.formUnion([metadata(kind, loser), metadata(kind, keeper)])
            case .makeRoot(let tag, let parent):
                keys.formUnion([RowKey(entity: .tag, instanceID: tag), RowKey(entity: .tag, instanceID: parent)])
            case .relink(let blob, let document):
                keys.insert(RowKey(entity: .document, instanceID: document))
                for entity in [RowKey.Entity.file, .thumbnail, .text] {
                    keys.insert(RowKey(entity: entity, instanceID: blob))
                }
            case .revive(let tombstone):
                for kind in MetadataKind.allCases { keys.insert(metadata(kind, tombstone)) }
            }
        }
        return keys
    }

    private static func key(of model: any PersistentModel) -> RowKey? {
        switch model {
        case let document as Document: RowKey(entity: .document, instanceID: document.instanceID)
        case let tag as Tag: RowKey(entity: .tag, instanceID: tag.instanceID)
        case let record as Correspondent: RowKey(entity: .correspondent, instanceID: record.instanceID)
        case let record as DocumentType: RowKey(entity: .documentType, instanceID: record.instanceID)
        case let file as DocumentFile: RowKey(entity: .file, instanceID: file.instanceID)
        case let thumbnail as DocumentThumbnail: RowKey(entity: .thumbnail, instanceID: thumbnail.instanceID)
        case let text as DocumentText: RowKey(entity: .text, instanceID: text.instanceID)
        default: nil
        }
    }

    /// `state` with the records of `partial` in place of its own: what the run plans the next pass on.
    static func overlay(_ state: RepairSnapshot, with partial: RepairSnapshot) -> RepairSnapshot {
        func replaced<T: KeeperOrdered>(_ old: [T], _ new: [T]) -> [T] {
            let byID = Dictionary(new.map { ($0.instanceID, $0) }, uniquingKeysWith: { first, _ in first })
            var seen: Set<UUID> = []
            return old.map { record in
                guard seen.insert(record.instanceID).inserted, let fresh = byID[record.instanceID] else {
                    return record
                }
                return fresh
            }
        }
        return RepairSnapshot(
            documents: replaced(state.documents, partial.documents),
            metadata: replaced(state.metadata, partial.metadata), blobs: relinked(state.blobs, partial.blobs))
    }

    /// A blob the pass linked stays listed, now with its link; the planner treats it like a kind in the
    /// document's `linkedBlobs`.
    private static func relinked(_ old: [BlobSnapshot], _ new: [BlobSnapshot]) -> [BlobSnapshot] {
        let linked = Set(new.filter { $0.linkedDocumentInstanceID != nil }.map(\.instanceID))
        return old.filter { !linked.contains($0.instanceID) } + new.filter { $0.linkedDocumentInstanceID != nil }
    }
}

/// Runs the repair off the main actor, one run at a time per call (`RepairScheduler` keeps runs from
/// overlapping). Logs each run's report at `.notice` in `Log.repair`.
///
/// A model actor written out instead of `@ModelActor`, whose generated `init` takes no clock. Each pass reads
/// through a fresh `ModelContext` (`RepairRun`), so no context caches values from an earlier read.
public actor RepairRunner: ModelActor, RepairRunning {
    public nonisolated let modelExecutor: any ModelExecutor
    public nonisolated let modelContainer: ModelContainer
    /// The time of a run; the app's clock unless a test passes its own.
    private let clock: @Sendable () -> Date
    /// The dedupe's sightings of this store (pklnx/dokumentum-legacy#363); `nil` keeps none.
    private let sightings: DedupeSightings?

    /// `sightings` has no default (pklnx/dokumentum-legacy#363, N1 of the reviews of pklnx/dokumentum-legacy#384): `RepairScheduler.start` passes those of a launch
    /// that keeps them, and every other caller says `nil`.
    public init(
        modelContainer: ModelContainer, clock: @escaping @Sendable () -> Date = { Date() },
        sightings: DedupeSightings?
    ) {
        self.modelExecutor = DefaultSerialModelExecutor(modelContext: ModelContext(modelContainer))
        self.modelContainer = modelContainer
        self.clock = clock
        self.sightings = sightings
    }

    /// One run with the dedupe's gate (`RepairScheduler` builds it before the run); `nil` if reading or saving failed
    /// (logged). A failed pass is not saved; the next run tries again. There is no overload without the gate: a
    /// default once sent the app's runs to `.never` unseen (3b's first attempt, pklnx/dokumentum-legacy#380).
    @discardableResult
    public func run(hasCompletedImport: Bool, dedupe gate: DedupeGate) -> RepairReport? {
        do {
            let report = try RepairRun.perform(
                in: modelContainer, now: clock(), hasCompletedImport: hasCompletedImport, dedupe: gate,
                sightings: sightings)
            Self.log(report)
            return report
        } catch {
            Log.repair.error("Repair run failed: \(Log.code(of: error), privacy: .public)")
            return nil
        }
    }

    private static func log(_ report: RepairReport) {
        let applied = report.passes.map { "\($0.pass.rawValue) \($0.applied.count)" }.joined(separator: ", ")
        let counts = report.counts
        Log.repair.notice(
            """
            Repair run: applied [\(applied, privacy: .public)], skipped \(report.skipped.count, privacy: .public), \
            saves \(report.saves, privacy: .public), relink waiting \(report.relinkWaiting, privacy: .public); orphans \(counts.orphanFiles, privacy: .public)/\
            \(counts.orphanThumbnails, privacy: .public)/\(counts.orphanTexts, privacy: .public), doubles \
            \(counts.documentsWithTwoFiles, privacy: .public)/\(counts.documentsWithTwoThumbnails, privacy: .public)/\
            \(counts.documentsWithTwoTexts, privacy: .public), id groups \
            \(counts.idGroupsWithSeveralRecords, privacy: .public), tombstones \(counts.tombstones, privacy: .public); \
            metadata copies \(report.metadataCopies.groups, privacy: .public), tied \
            \(report.metadataCopies.tied, privacy: .public), differing \(report.metadataCopies.differing, privacy: .public)
            """)
        let dedupe = report.dedupe
        guard dedupe.ran else { return }
        let deferred = dedupe.counts
        Log.repair.notice(
            """
            Repair dedupe (\(dedupe.mode.rawValue, privacy: .public)): deleted \(dedupe.applied.count, privacy: .public), held changed \
            \(dedupe.heldCount(.changed), privacy: .public), held incomplete \(dedupe.heldCount(.incomplete), privacy: .public), \
            settling \(deferred.settling, privacy: .public), saves \(dedupe.saves, privacy: .public), failed batches \
            \(dedupe.failedBatches, privacy: .public); deferred groups: tied \(deferred.tiedGroups, privacy: .public), \
            conflict \(deferred.deferredConflict, privacy: .public), trash \(deferred.deferredTrash, privacy: .public), \
            processing \(deferred.deferredProcessing, privacy: .public), inconsistent \
            \(deferred.inconsistentGroups, privacy: .public), incomplete \(deferred.incomplete, privacy: .public), lossy \
            \(deferred.lossyCandidate, privacy: .public)
            """)
    }
}
