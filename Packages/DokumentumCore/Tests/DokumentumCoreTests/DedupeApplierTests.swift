import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The applier of pass 6 (#32, part 3b, pklnx/dokumentum-legacy#362; plan rev 4 on #38, 1.3, 1.4 and 4.2): G-cas on the whole group, the
/// keeper's bytes (N19, N2), and two deletes at once (N1): two appliers, and the dedupe against the purge.
struct DedupeApplierTests {
    // MARK: G-cas

    /// K and K2 share instance 1 (K2 holds other notes, so it is deferred and stays; K is shown, by the token); L is
    /// instance 2 and goes against K; S, instance 3, holds another title, so it is deferred and stays. The plan deletes L
    /// only.
    static let group = [
        DedupeSpec("K", instance: 1, token: 1),
        DedupeSpec("K2", instance: 1, token: 3).with { $0.notes = "Hinweis" },
        DedupeSpec("L", instance: 2, token: 1),
        DedupeSpec("S", instance: 3, token: 1).with { $0.title = "Anderer Brief" },
    ]

    enum Edit: String, CaseIterable, CustomTestStringConvertible {
        /// The loser's notes.
        case loser
        /// The keeper's title.
        case keeper
        /// The keeper is deleted (a purge, another device's delete).
        case keeperDeleted
        /// The sibling of the keeper's `instanceID` becomes the copy a reader shows for it (edited later), and it differs
        /// from L, so 4c would now defer L.
        case keepersInstance
        /// A sibling that is neither loser nor keeper (S) gets notes.
        case sibling
        /// A row with the same `id` arrives.
        case arrival

        var testDescription: String { rawValue }

        /// Saves the edit from a context of its own.
        func apply(to store: DedupeStoreFixture, keys: [String: PersistentIdentifier], id: UUID) throws {
            switch self {
            case .loser:
                try store.edit(try #require(keys["L"])) { document, _ in document.notes = "Neu" }
            case .keeper:
                try store.edit(try #require(keys["K"])) { document, _ in document.title = "Brief vom Amt" }
            case .keeperDeleted:
                try store.edit(try #require(keys["K"])) { document, context in context.delete(document) }
            case .keepersInstance:
                try store.edit(try #require(keys["K2"])) { document, _ in
                    document.modifiedAt = dedupeStart.addingTimeInterval(60)
                }
            case .sibling:
                try store.edit(try #require(keys["S"])) { document, _ in document.notes = "Neu" }
            case .arrival:
                try store.insert([DedupeSpec("N", instance: 4, token: 1)], id: id)
            }
        }
    }

    /// Another context edits L, K, a row of the keeper's `instanceID` or another sibling, deletes K, or inserts a row of
    /// the group, before the re-check: the group writes nothing and is held as changed. *Counter-proofs:* re-checking
    /// only the loser and its keeper lets the keeper's `instanceID`, the sibling and the arrival through (L is deleted);
    /// comparing the rows without the set of identifiers lets the deleted keeper through to the bytes step.
    @Test(arguments: Edit.allCases)
    func aChangeOfAnyRowOfTheGroupHoldsIt(edit: Edit) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let id = UUID()
        let keys = try store.insert(Self.group, id: id)
        let report = try store.run(beforeCheck: { pass in
            guard pass == .dedupe else { return }
            try edit.apply(to: store, keys: keys, id: id)
        })
        #expect(report.dedupe.applied.isEmpty)
        #expect(report.dedupe.held[.changed] == [id])
        #expect(report.saves == 0)
        #expect(try store.keys().contains(try #require(keys["L"])))
    }

    /// The same edits after the delete context read the group, before the bytes step or before the last check: held as
    /// changed. A keeper deleted before the bytes step is `changed` too, not `incomplete` (its file record is gone with
    /// it; carried over from the second review of pklnx/dokumentum-legacy#380 for 3c). *Counter-proof:* the bytes step answering `.incomplete`
    /// for a missing file record fails the keeper's case before the bytes.
    @Test(arguments: Edit.allCases, [true, false])
    func aChangeBeforeTheLastCheckHoldsTheGroup(edit: Edit, beforeTheBytes: Bool) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let id = UUID()
        let keys = try store.insert(Self.group, id: id)
        let change: @Sendable ([UUID]) -> Void = { _ in
            do {
                try edit.apply(to: store, keys: keys, id: id)
            } catch {
                Issue.record(error)
            }
        }
        let hooks =
            beforeTheBytes ? DedupePass.Hooks(beforeBytes: change) : DedupePass.Hooks(beforeLastCheck: change)
        let report = try store.run(hooks: hooks)
        #expect(report.dedupe.applied.isEmpty)
        #expect(report.dedupe.held[.changed] == [id], "\(report.dedupe.held)")
        #expect(report.dedupe.counts.incomplete == 0, "a change counted as missing bytes")
        #expect(try store.keys().contains(try #require(keys["L"])))
    }

    /// The planner defers a loser with a reference to a tombstone (`lossy`), and a row state does not show it: the tag
    /// or the correspondent of both rows becomes a tombstone before the re-check. The group is held as changed
    /// (second review of pklnx/dokumentum-legacy#380, B1). *Counter-proof:* comparing the row states only, without the snapshot, deletes L.
    @Test(arguments: ["tag", "correspondent"])
    func aReferenceThatBecomesATombstoneHoldsTheGroup(reference: String) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let id = UUID()
        let both = { (spec: DedupeSpec) in
            spec.with {
                $0.tags = ["Haus"]
                $0.correspondent = "Stadtwerke"
            }
        }
        let keys = try store.insert([both(DedupeSpec("K", token: 1)), both(DedupeSpec("L", token: 2))], id: id)
        let report = try store.run(beforeCheck: { pass in
            guard pass == .dedupe else { return }
            let context = ModelContext(store.container)
            if reference == "tag" {
                try DedupeStoreFixture.tag("Haus", in: context).mergedIntoID = UUID()
            } else {
                try DedupeStoreFixture.correspondent("Stadtwerke", in: context).mergedIntoID = UUID()
            }
            try context.save()
        })
        #expect(report.dedupe.applied.isEmpty)
        #expect(report.dedupe.held[.changed] == [id])
        #expect(try store.keys().contains(try #require(keys["L"])))
    }

    /// The loser's inverse records (its correspondent and its tags) are compared right before the save: a rename of
    /// its tag in the window before the last check holds the group (the whole-row save would write the old name back).
    @Test func aChangedInverseRecordHoldsTheGroup() throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let id = UUID()
        let both = { (spec: DedupeSpec) in
            spec.with {
                $0.tags = ["Haus"]
                $0.correspondent = "Stadtwerke"
            }
        }
        let keys = try store.insert([both(DedupeSpec("K", token: 1)), both(DedupeSpec("L", token: 2))], id: id)
        let hooks = DedupePass.Hooks(beforeLastCheck: { _ in
            do {
                let context = ModelContext(store.container)
                let tag = try DedupeStoreFixture.tag("Haus", in: context)
                tag.name = "Wohnung"
                try context.save()
            } catch {
                Issue.record(error)
            }
        })
        let report = try store.run(hooks: hooks)
        #expect(report.dedupe.applied.isEmpty)
        #expect(report.dedupe.held[.changed] == [id])
        #expect(try store.keys().contains(try #require(keys["L"])))
    }

    // MARK: The bytes (N19, N2)

    enum Bytes: String, CaseIterable, CustomTestStringConvertible {
        /// K's file is linked and holds no data.
        case emptyFile
        /// K's file holds another number of bytes than its `fileSize`.
        case wrongSize
        /// K's text is empty while L's is not.
        case emptyText

        var testDescription: String { rawValue }
    }

    /// The keeper's bytes are read before the delete: without them the group is held as `incomplete` and counted, and
    /// both rows stay. *Counter-proof:* skipping the read deletes L.
    @Test(arguments: Bytes.allCases)
    func aKeeperWithoutItsBytesHoldsTheGroup(bytes: Bytes) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let id = UUID()
        let keeper = DedupeSpec("K", token: 1).with {
            switch bytes {
            case .emptyFile:
                $0.pdf = Data()
                $0.fileSize = 3_000
            case .wrongSize:
                $0.fileSize = 2_999
            case .emptyText:
                $0.extractedText = ""
            }
        }
        let loser = DedupeSpec("L", token: 2).with { $0.fileSize = keeper.fileSize }
        try store.insert([keeper, loser], id: id)
        let report = try store.run()
        #expect(report.dedupe.applied.isEmpty)
        #expect(report.dedupe.held[.incomplete] == [id])
        #expect(report.dedupe.counts.incomplete == 1)
        #expect(report.saves == 0)
        #expect(try store.keys().count == 2)
    }

    // MARK: N1, two deletes at once

    /// Two appliers in one store: the second runs inside the first one's window (after its last check, before its
    /// save), or before its re-check. The loser is deleted once, with no trap and no failed batch; the keeper and its
    /// blobs stay; with an inline PDF and with one in external storage (`DedupeProbeTests.sizes`). *Counter-proof:* a
    /// delete context without the blob rows loaded traps at the outer save.
    @Test(arguments: [true, false], DedupeProbeTests.sizes)
    func twoAppliersAtOnceDeleteTheLoserOnce(insideTheWindow: Bool, bytes: Int) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let pdf = { (spec: DedupeSpec) in spec.with { $0.pdf = Data(repeating: 7, count: bytes) } }
        let keys = try store.insert([pdf(DedupeSpec("K", token: 1)), pdf(DedupeSpec("L", token: 2))])
        let inner = MutexBox<RepairReport?>(nil)
        let failure = MutexBox<String?>(nil)
        let other: @Sendable () -> Void = {
            guard inner.value == nil else { return }
            do {
                let report = try store.run()
                inner.mutate { $0 = report }
            } catch {
                failure.mutate { $0 = "\(error)" }
            }
        }
        let outer =
            insideTheWindow
            ? try store.run(hooks: DedupePass.Hooks(beforeSave: { _ in other() }))
            : try store.run(beforeCheck: { pass in if pass == .dedupe { other() } })
        #expect(failure.value == nil)
        #expect(try #require(inner.value).dedupe.applied.count == 1)
        #expect(outer.dedupe.failedBatches == 0, "\(outer.dedupe)")
        if insideTheWindow {
            #expect(outer.dedupe.applied.count == 1, "its save of a row already deleted returns")
        } else {
            #expect(outer.dedupe.applied.isEmpty)
            #expect(outer.dedupe.heldCount(.changed) == 1, "the re-check sees the group without L")
        }
        #expect(try store.keys() == [try #require(keys["K"])])
        #expect(try store.blobCounts() == [1, 1, 1])
    }

    /// The dedupe against the purge on a trashed pair (K trashed one second after L, so the dedupe may delete L): the
    /// purge deletes the loser, or the keeper, inside the dedupe's window. No trap and no failed batch, and no live row is
    /// deleted. When the purge deletes the keeper, the document leaves the Trash, as the purge of the keeper would have
    /// done anyway (the window's residual: L's own purge time was later, by its own sighting). With an inline PDF and with
    /// one in external storage: the applier reads no keeper data in the delete context, so neither traps.
    @Test(arguments: [true, false], DedupeProbeTests.sizes)
    func theDedupeAgainstThePurge(purgeDeletesTheKeeper: Bool, bytes: Int) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let suite = TestDefaultsSuite(topic: "TrashSightings")
        defer { suite.remove() }
        let sightings = TrashSightings(defaultsSuite: suite.name)
        let loserTrashed = dedupeStart
        let keeperTrashed = dedupeStart.addingTimeInterval(1)
        let keys = try store.insert([
            DedupeSpec("K", token: 1).with {
                $0.deletedAt = keeperTrashed
                $0.pdf = Data(repeating: 7, count: bytes)
            },
            DedupeSpec("L", token: 2).with {
                $0.deletedAt = loserTrashed
                $0.pdf = Data(repeating: 7, count: bytes)
            },
        ])
        // The purge's sightings: the row it deletes was seen at its trashing, the other 20 days later (not yet due).
        let late = dedupeStart.addingTimeInterval(20 * purgeDay)
        sightings.replace(with: [
            TrashSighting.Key(instanceID: instance(1), deletedAt: keeperTrashed): purgeDeletesTheKeeper
                ? keeperTrashed : late,
            TrashSighting.Key(instanceID: instance(1), deletedAt: loserTrashed): purgeDeletesTheKeeper
                ? late : loserTrashed,
        ])
        let purged = MutexBox<TrashPurgeReport?>(nil)
        let hooks = DedupePass.Hooks(beforeSave: { _ in
            guard purged.value == nil else { return }
            let report = try? TrashPurge.perform(
                in: store.container, now: dedupeStart.addingTimeInterval(40 * purgeDay), mode: .noGate,
                lastImportStart: nil, retention: .standard, sightings: sightings)
            purged.mutate { $0 = report }
        })
        let report = try store.run(hooks: hooks)
        #expect(try #require(purged.value).deleted == 1)
        #expect(report.dedupe.failedBatches == 0)
        #expect(report.dedupe.applied.count == 1)
        #expect(try store.keys().isEmpty == purgeDeletesTheKeeper)
        if !purgeDeletesTheKeeper {
            #expect(try store.keys() == [try #require(keys["K"])])
        }
        let remaining = try store.blobCounts()
        #expect(remaining == (purgeDeletesTheKeeper ? [0, 0, 0] : [1, 1, 1]))
    }

    /// A failed save rolls its batch back and deletes nothing; the next run deletes.
    @Test func aFailedSaveDeletesNothingAndTheNextRunDeletes() throws {
        struct Planted: Error {}
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([DedupeSpec("K", token: 1), DedupeSpec("L", token: 2)])
        let failed = try store.run(hooks: DedupePass.Hooks(save: { _ in throw Planted() }))
        #expect(failed.dedupe.failedBatches == 1)
        #expect(failed.dedupe.applied.isEmpty)
        #expect(failed.saves == 0)
        #expect(try store.keys().count == 2)
        let retried = try store.run()
        #expect(retried.dedupe.applied.count == 1)
        #expect(try store.keys().count == 1)
    }

    /// A pair whose PDFs lie in external storage: the bytes step reads the keeper's 2.1 MB and the loser goes.
    @Test func aPairWithExternalPDFsGoes() throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let pdf = { (spec: DedupeSpec) in spec.with { $0.pdf = Data(repeating: 7, count: 2_100_000) } }
        try store.insert([pdf(DedupeSpec("K", token: 1)), pdf(DedupeSpec("L", token: 2))])
        let report = try store.run()
        #expect(report.dedupe.applied.count == 1)
        #expect(try store.blobCounts() == [1, 1, 1])
    }

    /// A throw from the repair's hook after a saved batch: the pass stops, the run reports `.dedupe` as failed, and the
    /// report keeps the first batch's 50 deletes and its save (first review of pklnx/dokumentum-legacy#380, N6). *Counter-proof:* dropping the
    /// partial report on the throw loses them.
    @Test func aThrowAfterASavedBatchKeepsThePartialReport() throws {
        struct Planted: Error {}
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        for _ in 0..<120 { try store.insert([DedupeSpec("K", token: 1), DedupeSpec("L", token: 2)]) }
        let calls = MutexBox(0)
        let report = try store.run(beforeCheck: { pass in
            guard pass == .dedupe else { return }
            calls.mutate { $0 += 1 }
            if calls.value == 2 { throw Planted() }
        })
        #expect(report.failed == [.dedupe])
        #expect(report.dedupe.failed)
        #expect(report.dedupe.applied.count == 50)
        #expect(report.dedupe.saves == 1)
        #expect(report.saves == 1)
        #expect(try store.keys().count == 190)
    }

    /// G-batch: 120 groups go in three saves of at most 50 groups.
    @Test func atMostFiftyGroupsGoPerSave() throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        for _ in 0..<120 { try store.insert([DedupeSpec("K", token: 1), DedupeSpec("L", token: 2)]) }
        let report = try store.run()
        #expect(report.dedupe.applied.count == 120)
        #expect(report.dedupe.saves == 3)
        #expect(try store.keys().count == 120)
    }
}
