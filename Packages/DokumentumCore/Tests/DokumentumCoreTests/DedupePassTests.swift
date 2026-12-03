import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Pass 6 on a store (#32, part 3b, pklnx/dokumentum-legacy#362; plan rev 4 on #38, 4.2): the store read, the gate's mode, `CheckedRepair`
/// with the dedupe, the token from the row (B1, B2), a late older copy and the all-or-none rule.
struct DedupePassTests {
    static let keeper = DedupeSpec("K", token: 1)
    static let loser = DedupeSpec("L", token: 2)

    // MARK: CheckedRepair with the dedupe

    /// Two importer copies: the one with the larger token goes, with its file, thumbnail and text; the keeper is not
    /// written. A second run applies nothing and saves nothing (I7). *Counter-proof:* an applier that deletes the
    /// keeper fails `CheckedRepair` (D1, D2 and the end state).
    @Test func aPairLosesTheRowWithTheLargerTokenAndASecondRunSavesNothing() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let keys = try store.insert([Self.keeper, Self.loser])
        let keeper = try #require(keys["K"])
        let keeperBefore = try #require(try store.states()[keeper])

        let first = try await CheckedRepair.run(store.store, dedupe: DedupeGate(mode: .noGate))
        #expect(first.report.dedupe.applied.map(\.loser.id) == [keys["L"]])
        #expect(first.report.dedupe.applied.map(\.keeper.id) == [keys["K"]])
        #expect(first.report.saves == 1)
        #expect(try store.keys() == [keeper])
        #expect(try store.states()[keeper] == keeperBefore, "nothing is written to the keeper")
        #expect(try store.blobCounts() == [1, 1, 1], "the loser's blobs went with it, no orphan")

        let second = try await CheckedRepair.run(store.store, dedupe: DedupeGate(mode: .noGate))
        #expect(second.report.dedupe.ran)
        #expect(second.report.dedupe.applied.isEmpty)
        #expect(second.report.saves == 0)
        #expect(second.report.dedupe.counts.isZero)
    }

    /// Three copies in two `instanceID`s: both losers go in one save, the keeper is the row of the smaller `instanceID`.
    @Test func aGroupOfThreeLosesBothLosersInOneSave() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let keys = try store.insert([
            DedupeSpec("K", instance: 1, token: 5), DedupeSpec("L", instance: 1, token: 6),
            DedupeSpec("M", instance: 2, token: 1),
        ])
        let repair = try await CheckedRepair.run(store.store, dedupe: DedupeGate(mode: .noGate))
        #expect(Set(repair.report.dedupe.applied.map(\.loser.id)) == [keys["L"], keys["M"]])
        #expect(repair.report.dedupe.saves == 1)
        #expect(try store.keys() == [try #require(keys["K"])])
    }

    // MARK: The gate's mode

    /// `.never` (the app's gate after 3b), `.importGate` without `cloudKitAllowed`, and `.importGate` with it (no
    /// sightings before part 3c, so every run is a first sighting) delete nothing; the group counts as settling.
    @Test(arguments: [
        DedupeGate.never, DedupeGate(mode: .importGate, lastImportStart: dedupeTime),
        DedupeGate(mode: .importGate, lastImportStart: dedupeTime, cloudKitAllowed: true),
    ])
    func aGateThatDoesNotReleaseDeletesNothing(gate: DedupeGate) async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([Self.keeper, Self.loser])
        let before = try store.states()

        let repair = try await CheckedRepair.run(store.store, dedupe: gate)
        #expect(repair.report.dedupe.ran)
        #expect(repair.report.dedupe.applied.isEmpty)
        #expect(repair.report.dedupe.counts.settling == 1)
        #expect(repair.report.saves == 0)
        #expect(try store.states() == before)
    }

    /// `RepairRunner` has no run without the gate (pklnx/dokumentum-legacy#363): it runs with the gate it is given, `.never` deleting nothing and
    /// `.noGate` deleting. Counter-proof: a runner that drops the gate for `.never` fails the second half.
    @Test func theRunnerRunsWithTheGateItIsGiven() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([Self.keeper, Self.loser])
        let runner = RepairRunner(modelContainer: store.container, clock: { dedupeTime }, sightings: nil)
        let never = try #require(await runner.run(hasCompletedImport: true, dedupe: .never))
        #expect(never.dedupe.applied.isEmpty)
        #expect(never.dedupe.mode == .never)
        #expect(try store.keys().count == 2)
        let local = try #require(await runner.run(hasCompletedImport: true, dedupe: DedupeGate(mode: .noGate)))
        #expect(local.dedupe.applied.count == 1)
        #expect(local.dedupe.mode == .noGate)
        #expect(try store.keys().count == 1)
    }

    /// G-state: a run whose earlier pass applies something does not dedupe; the next run does.
    @Test func aRunWhoseEarlierPassWritesDoesNotDedupe() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([Self.keeper, Self.loser])
        // Two live tags of one name: pass 2 merges them.
        let context = ModelContext(store.container)
        context.insert(DokumentumCore.Tag(name: "Haus", createdAt: dedupeStart))
        context.insert(DokumentumCore.Tag(name: "Haus", createdAt: dedupeStart.addingTimeInterval(1)))
        try context.save()

        let first = try store.run()
        #expect(!first.plan.isEmpty)
        #expect(!first.dedupe.ran)
        #expect(try store.keys().count == 2)
        let second = try store.run()
        #expect(second.dedupe.ran)
        #expect(second.dedupe.applied.count == 1)
    }

    /// A document of its own (another `id`) whose correspondent is a tombstone of a live record: pass 1 re-points it.
    private static func addARepoint(to store: DedupeStoreFixture) throws -> PersistentIdentifier {
        let keys = try store.insert([DedupeSpec("D", instance: 9, token: 1).with { $0.correspondent = "Alt" }])
        let context = ModelContext(store.container)
        let live = try DedupeStoreFixture.correspondent("Neu", in: context)
        let old = try DedupeStoreFixture.correspondent("Alt", in: context)
        (old.mergedIntoID, old.mergedAt) = (live.id, dedupeStart)
        try context.save()
        return try #require(keys["D"])
    }

    /// G-state with a pass that failed (its hook throws) or that met another save: the dedupe does not run.
    /// *Counter-proofs:* dropping `failed`, or `metAnotherSave`, from the condition lets it run and delete.
    @Test(arguments: ["failed", "metAnotherSave"])
    func aRunWhoseEarlierPassFailedOrMetAnotherSaveDoesNotDedupe(outcome: String) throws {
        struct Planted: Error {}
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([Self.keeper, Self.loser])
        let document = try Self.addARepoint(to: store)
        let report =
            outcome == "failed"
            ? try store.run(afterPlanning: { pass, _ in if pass == .repoint { throw Planted() } })
            : try store.run(beforeCheck: { pass in
                guard pass == .repoint else { return }
                try store.edit(document) { row, _ in row.notes = "Neu" }
            })
        if outcome == "failed" {
            #expect(report.failed == [.repoint])
        } else {
            #expect(report.passes.contains { $0.metAnotherSave })
        }
        #expect(!report.dedupe.ran)
        #expect(report.dedupe.applied.isEmpty)
        #expect(try store.keys().count == 3)
    }

    /// The CloudKit switch: `.importGate` with a settle of zero and an import that started at the run's time releases the
    /// group on the run's first sighting, and deletes only with `cloudKitAllowed` (second review of pklnx/dokumentum-legacy#380, N2).
    /// *Counter-proof:* ignoring `cloudKitAllowed` deletes with `false`.
    @Test(arguments: [true, false])
    func theCloudKitSwitchDecidesAtASettleOfZero(cloudKitAllowed: Bool) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([Self.keeper, Self.loser])
        let gate = DedupeGate(
            mode: .importGate, lastImportStart: dedupeTime, settle: 0, cloudKitAllowed: cloudKitAllowed)
        let report = try store.run(gate)
        #expect(report.dedupe.applied.count == (cloudKitAllowed ? 1 : 0))
        #expect(report.dedupe.counts.settling == (cloudKitAllowed ? 0 : 1))
        #expect(try store.keys().count == (cloudKitAllowed ? 1 : 2))
    }

    // MARK: B1 and B2: the token comes from the row

    /// The keeper is the row with the smaller token, also when it was created later and modified at the same time.
    /// *Counter-proof:* the store read filling the token as `nil` on one side leaves both rows (tied).
    @Test func theTokenComesFromTheRow() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let keys = try store.insert([
            DedupeSpec("Later", token: 1).with { $0.createdAt = dedupeStart.addingTimeInterval(60) },
            DedupeSpec("Earlier", token: 2),
        ])
        let repair = try await CheckedRepair.run(store.store, dedupe: DedupeGate(mode: .noGate))
        #expect(repair.report.dedupe.applied.map(\.loser.id) == [keys["Earlier"]])
        #expect(try store.keys() == [try #require(keys["Later"])])
    }

    /// B2: a row without a token and one with a token of one `instanceID` are tied: both stay, counted.
    @Test func aRowWithoutATokenAndOneWithATokenAreTied() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([DedupeSpec("Old", token: nil), DedupeSpec("New", token: 1)])
        let repair = try await CheckedRepair.run(store.store, dedupe: DedupeGate(mode: .noGate))
        #expect(repair.report.dedupe.applied.isEmpty)
        #expect(repair.report.dedupe.counts.tiedGroups == 1)
        #expect(try store.keys().count == 2)
    }

    // MARK: A late older copy (body test 11)

    /// After the dedupe, a row of a smaller `instanceID` arrives. If it is ready, the earlier keeper becomes a loser and
    /// goes; if it is not complete (its file has not arrived), the group is deferred and counted. *Counter-proof:* the
    /// store read filling `instanceID` with a constant makes the late row a loser of the earlier keeper.
    @Test(arguments: [true, false])
    func aLateOlderCopyBecomesTheKeeperIfItIsReady(ready: Bool) async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let id = UUID()
        let keys = try store.insert(
            [DedupeSpec("K", instance: 2, token: 1), DedupeSpec("L", instance: 2, token: 2)], id: id)
        _ = try await CheckedRepair.run(store.store, dedupe: DedupeGate(mode: .noGate))
        #expect(try store.keys() == [try #require(keys["K"])])

        let late = try store.insert(
            [DedupeSpec("M", instance: 1, token: 3).with { $0.file = ready }], id: id)
        let repair = try await CheckedRepair.run(store.store, dedupe: DedupeGate(mode: .noGate))
        if ready {
            #expect(repair.report.dedupe.applied.map(\.loser.id) == [keys["K"]])
            #expect(try store.keys() == [try #require(late["M"])])
        } else {
            #expect(repair.report.dedupe.applied.isEmpty)
            #expect(repair.report.dedupe.counts.incomplete == 1)
            #expect(try store.keys().count == 2)
        }
    }

    // MARK: All or none

    /// A group with two deletes, one of whose rows another context edits before the re-check: neither is deleted.
    /// *Counter-proof:* applying per operation deletes the unedited loser.
    @Test func aGroupWithOneChangedLoserDeletesNeither() throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let keys = try store.insert([
            DedupeSpec("K", token: 1), DedupeSpec("L1", token: 2), DedupeSpec("L2", token: 3),
        ])
        let edited = try #require(keys["L2"])
        let report = try store.run(beforeCheck: { pass in
            guard pass == .dedupe else { return }
            try store.edit(edited) { document, _ in document.notes = "Edited" }
        })
        #expect(report.dedupe.applied.isEmpty)
        #expect(report.dedupe.heldCount(.changed) == 1)
        #expect(report.saves == 0)
        #expect(try store.keys().count == 3)
    }
}

extension DedupeGate: CustomTestStringConvertible {
    public var testDescription: String {
        "\(mode.rawValue)\(cloudKitAllowed ? ", CloudKit allowed" : "")"
    }
}
