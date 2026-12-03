import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

/// Pass 4 on real stores, for files, thumbnails and texts: relink only, never unlink or delete; orphans and
/// doubles are counted.
struct BlobRepairTests {
    /// A blob that arrived before its document stays unlinked, and is linked once the document arrives.
    @Test(arguments: BlobKind.allCases)
    func aBlobThatArrivedEarlyIsRelinkedWhenItsDocumentArrives(kind: BlobKind) async throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        try store.seed(RepairSnapshot(blobs: [blob(kind, 10, documentID: 1)]))
        let early = try await CheckedRepair.run(store)
        #expect(early.plan.isEmpty, "no document yet")
        #expect(early.report.counts == counts(orphans: kind))

        try store.seed(RepairSnapshot(documents: [document(1)]))
        let repair = try await CheckedRepair.run(store)
        #expect(repair.plan.operations == [.relink(blob: uuid(10), to: uuid(1))])
        #expect(repair.after.blob(10)?.linkedDocumentInstanceID == uuid(1))
        #expect(repair.report.counts == RepairCounts())
    }

    /// Two unlinked candidates for one document: the `keeperOrder` minimum is linked, whatever the insertion
    /// order; the other stays unlinked and is counted.
    @Test(arguments: BlobKind.allCases, [false, true])
    func twoCandidatesLinkTheOldest(kind: BlobKind, olderFirst: Bool) async throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        let candidates = [blob(kind, 10, created: 5, documentID: 1), blob(kind, 11, created: 9, documentID: 1)]
        try store.seed(RepairSnapshot(documents: [document(1)], blobs: olderFirst ? candidates : candidates.reversed()))

        let repair = try await CheckedRepair.run(store)
        #expect(repair.plan.operations == [.relink(blob: uuid(10), to: uuid(1))])
        #expect(repair.after.blob(11)?.linkedDocumentInstanceID == nil)
        #expect(repair.report.counts == counts(doubles: kind))
    }

    /// A document that has a blob of that kind gets no second, and nothing is unlinked or deleted: an orphan
    /// and a double stay as they are and are counted.
    @Test(arguments: BlobKind.allCases)
    func orphansAndDoublesStayUntouched(kind: BlobKind) async throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        try store.seed(
            RepairSnapshot(
                documents: [document(1)],
                blobs: [
                    blob(kind, 10, documentID: 1, linkedTo: 1), blob(kind, 11, created: 1, documentID: 1),
                    blob(kind, 12, documentID: 7),
                ]))

        let repair = try await CheckedRepair.run(store)
        #expect(repair.plan.isEmpty)
        #expect(repair.report.saves == 0)
        #expect(repair.after.blobs.count == 3)
        #expect(repair.report.counts == counts(orphans: kind, doubles: kind))
    }

    /// A file linked to the document does not keep its text from being linked.
    @Test func otherKindsDoNotCompete() async throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        try store.seed(
            RepairSnapshot(
                documents: [document(1)],
                blobs: [blob(.file, 10, documentID: 1, linkedTo: 1), blob(.text, 11, documentID: 1)]))

        let repair = try await CheckedRepair.run(store)
        #expect(repair.plan.operations == [.relink(blob: uuid(11), to: uuid(1))])
    }

    // MARK: Pass 4's wait on a store that syncs (pklnx/dokumentum-legacy#408)

    static let settle = DedupeGate.standardSettle
    static let day: TimeInterval = 24 * 60 * 60

    /// A CloudKit store's gate with the import start `start` (the dedupe's switch on, as in the two-device suite).
    static func cloudKit(_ start: Date?) -> DedupeGate {
        DedupeGate(mode: .importGate, lastImportStart: start, settle: settle, cloudKitAllowed: true)
    }

    /// Y without a blob of `kind` and an unlinked blob of that kind of Y's `id`.
    static func early(_ kind: BlobKind) -> RepairSnapshot {
        RepairSnapshot(documents: [document(1)], blobs: [blob(kind, 10, documentID: 1)])
    }

    /// On a CloudKit store an early blob waits for the settle (pklnx/dokumentum-legacy#408): the first run links nothing and stores a sighting;
    /// an import that starts the settle length after it, minus a second, links nothing; one that starts the settle length
    /// after it links the blob, and the next run drops the sighting. Every run is a `CheckedRepair`, planned with the run's
    /// `relinkable`. *Counter-proof:* `RepairRun.perform` passes `nil` as `relinkable` (the first run links).
    @Test(arguments: BlobKind.allCases)
    func onACloudKitStoreAnEarlyBlobWaitsForTheSettle(kind: BlobKind) async throws {
        let store = try TemporaryStore()
        let suite = TestDefaultsSuite(topic: "RelinkSightings")
        defer {
            store.remove()
            suite.remove()
        }
        let sightings = DedupeSightings(defaultsSuite: suite.name, storeIdentifier: "store-A")
        try store.seed(Self.early(kind))
        let t0 = repairTime
        let first = try await CheckedRepair.run(store, dedupe: Self.cloudKit(t0), now: t0, sightings: sightings)
        #expect(first.plan.isEmpty, "an early blob was linked on its first sighting")
        #expect(first.report.relinkWaiting == 1)
        #expect(sightings.relinkAll[uuid(10)]?.firstSeen == t0)
        #expect(sightings.relinkAll[uuid(10)]?.fingerprint.count == 64)

        let late = t0.addingTimeInterval(Self.settle + Self.day)
        let early = try await CheckedRepair.run(
            store, dedupe: Self.cloudKit(t0.addingTimeInterval(Self.settle - 1)), now: late, sightings: sightings)
        #expect(early.plan.isEmpty, "an import one second short of the settle released the blob")
        #expect(early.report.relinkWaiting == 1)

        let released = try await CheckedRepair.run(
            store, dedupe: Self.cloudKit(t0.addingTimeInterval(Self.settle)), now: late, sightings: sightings)
        #expect(released.plan.operations == [.relink(blob: uuid(10), to: uuid(1))])
        #expect(released.report.relinkWaiting == 0)
        #expect(released.after.blob(10)?.linkedDocumentInstanceID == uuid(1))

        let after = try await CheckedRepair.run(store, dedupe: Self.cloudKit(late), now: late, sightings: sightings)
        #expect(after.plan.isEmpty)
        #expect(sightings.relinkAll.isEmpty, "a linked blob kept its sighting")
    }

    /// A local store (`.noGate`) links an early blob at once and keeps no relink sighting.
    @Test(arguments: BlobKind.allCases)
    func onALocalStoreAnEarlyBlobIsLinkedAtOnce(kind: BlobKind) async throws {
        let store = try TemporaryStore()
        let suite = TestDefaultsSuite(topic: "RelinkSightings")
        defer {
            store.remove()
            suite.remove()
        }
        let sightings = DedupeSightings(defaultsSuite: suite.name, storeIdentifier: "store-A")
        try store.seed(Self.early(kind))
        let repair = try await CheckedRepair.run(store, dedupe: DedupeGate(mode: .noGate), sightings: sightings)
        #expect(repair.plan.operations == [.relink(blob: uuid(10), to: uuid(1))])
        #expect(repair.report.relinkWaiting == 0)
        #expect(sightings.storedRelink.sightings.isEmpty)
    }

    /// The gate of a Release build on a CloudKit store has the dedupe's switch off (`effectiveMode` is `.never`), and
    /// pass 4 still waits: the switch is about deletes (review N1 of the plan of pklnx/dokumentum-legacy#408). *Counter-proof:* `RepairRun`
    /// passes `gate.effectiveMode` to `RelinkSettle` (the first run links; the two-device suite does not see it, its gate
    /// has the switch on).
    @Test func onACloudKitStoreWithTheSwitchOffAnEarlyBlobStillWaits() async throws {
        let store = try TemporaryStore()
        let suite = TestDefaultsSuite(topic: "RelinkSightings")
        defer {
            store.remove()
            suite.remove()
        }
        let launch = DedupeLaunch.release(
            choice: .cloudKit, opened: .cloudKit, arguments: ["Dokumentum"], isRunningTests: false)
        let gate = launch.gate(lastImportStart: repairTime)
        #expect(gate.mode == .importGate)
        #expect(gate.effectiveMode == .never)
        let sightings = DedupeSightings(defaultsSuite: suite.name, storeIdentifier: "store-A")
        try store.seed(Self.early(.file))
        let first = try await CheckedRepair.run(store, dedupe: gate, sightings: sightings)
        #expect(first.plan.isEmpty, "the switch off let pass 4 link at once")
        #expect(first.report.relinkWaiting == 1)
        #expect(sightings.relinkAll[uuid(10)]?.firstSeen == repairTime)
    }

    // MARK: The synced file opened locally (pklnx/dokumentum-legacy#416)

    /// A Release launch of a CloudKit choice whose store opened `opened` (`.local`: the CloudKit open threw, and the same
    /// file opened without the mirroring).
    static func cloudKitChoice(
        opened: ArchiveStore.OpenedStore, arguments: [String] = ["Dokumentum"], isRunningTests: Bool = false
    ) -> DedupeLaunch {
        DedupeLaunch.release(choice: .cloudKit, opened: opened, arguments: arguments, isRunningTests: isRunningTests)
    }

    /// T1 (pklnx/dokumentum-legacy#416): on a CloudKit choice whose store opened locally, pass 4 links nothing. A blob that waits on a CloudKit
    /// store from `t0` is still unlinked in a run of the hold launch after the settle, although its gate carries an
    /// import start the settle length after the sighting; the launch has no import of this store
    /// (`hasCompletedImport: false`). The blob counts as waiting and keeps its first sighting, and the next CloudKit run
    /// with an import that started the settle length after `t0` links it at the old sighting.
    /// *Counter-proofs:* `relinkMode` ignoring `holdsRelink` (the code before pklnx/dokumentum-legacy#416), `relinkImportStart` returning
    /// `lastImportStart` on the hold, and `relinkSettle` handing `gate.mode` to `RelinkSettle.plan` each fail the hold
    /// run.
    @Test(arguments: BlobKind.allCases)
    func onTheSyncedFileOpenedLocallyAWaitingBlobStaysUnlinked(kind: BlobKind) async throws {
        let store = try TemporaryStore()
        let suite = TestDefaultsSuite(topic: "RelinkSightings")
        defer {
            store.remove()
            suite.remove()
        }
        let sightings = DedupeSightings(defaultsSuite: suite.name, storeIdentifier: "store-A")
        try store.seed(Self.early(kind))
        let t0 = repairTime
        let first = try await CheckedRepair.run(store, dedupe: Self.cloudKit(t0), now: t0, sightings: sightings)
        #expect(first.plan.isEmpty)
        #expect(sightings.relinkAll[uuid(10)]?.firstSeen == t0)

        let gate = Self.cloudKitChoice(opened: .local).gate(
            lastImportStart: t0.addingTimeInterval(Self.settle + Self.day))
        #expect(gate.mode == .never)
        #expect(gate.holdsRelink)
        #expect(gate.relinkMode == .importGate)
        #expect(gate.relinkImportStart == nil)
        let late = t0.addingTimeInterval(Self.settle + 2 * Self.day)
        let hold = try await CheckedRepair.run(
            store, hasCompletedImport: false, dedupe: gate, now: late, sightings: sightings)
        #expect(hold.plan.isEmpty, "the synced file opened locally linked a waiting blob")
        #expect(hold.report.relinkWaiting == 1)
        #expect(hold.after.blob(10)?.linkedDocumentInstanceID == nil)
        #expect(sightings.relinkAll[uuid(10)]?.firstSeen == t0, "the hold launch dropped or restarted the sighting")

        let back = try await CheckedRepair.run(
            store, dedupe: Self.cloudKit(t0.addingTimeInterval(Self.settle)), now: late, sightings: sightings)
        #expect(back.plan.operations == [.relink(blob: uuid(10), to: uuid(1))])
        #expect(back.report.relinkWaiting == 0)
    }

    /// T2 (pklnx/dokumentum-legacy#416): a blob first seen on the hold launch gets its sighting there, and the run links nothing. Its wait
    /// starts then, not at the next CloudKit launch. *Counter-proofs:* `relinkMode` ignoring `holdsRelink` (the blob is
    /// linked and no sighting is stored), and `relinkSettle` handing `gate.mode` to `RelinkSettle.plan`.
    @Test func aSightingTakenOnTheSyncedFileOpenedLocallyIsKept() async throws {
        let store = try TemporaryStore()
        let suite = TestDefaultsSuite(topic: "RelinkSightings")
        defer {
            store.remove()
            suite.remove()
        }
        let sightings = DedupeSightings(defaultsSuite: suite.name, storeIdentifier: "store-A")
        try store.seed(Self.early(.file))
        let t0 = repairTime
        let hold = try await CheckedRepair.run(
            store, hasCompletedImport: false, dedupe: Self.cloudKitChoice(opened: .local).gate(lastImportStart: nil),
            now: t0, sightings: sightings)
        #expect(hold.plan.isEmpty, "the synced file opened locally linked an early blob")
        #expect(hold.report.relinkWaiting == 1)
        #expect(sightings.relinkAll[uuid(10)]?.firstSeen == t0)
        #expect(sightings.relinkAll[uuid(10)]?.fingerprint.count == 64)
    }

    /// T3 (pklnx/dokumentum-legacy#416): every `.never` that is not the synced file links at once and holds nothing, each built as the app
    /// builds it: the local fallback's own file of a CloudKit choice (never mirrored, Q2 of pklnx/dokumentum-legacy#416), `DedupeGate.never`,
    /// the `-UITestLocalStore` launch (choice `.local`, a temporary folder), the Debug `-UITestSeed` launch (sample
    /// data in memory) and a test run (in memory). *Counter-proofs:* the hold on every `opened != .cloudKit` fails the
    /// fallback; the hold on every choice that is not in memory fails `-UITestLocalStore`.
    @Test func theLocalFallbackAndLaunchesOnAStoreOfTheirOwnLinkAtOnce() async throws {
        let gates: [(String, DedupeGate)] = [
            ("the local fallback", Self.cloudKitChoice(opened: .localFallback).gate(lastImportStart: nil)),
            ("DedupeGate.never", DedupeGate.never),
            (
                "-UITestLocalStore",
                DedupeLaunch.release(
                    choice: .local, opened: .local, arguments: ["Dokumentum", "-UITestLocalStore", "YES"],
                    isRunningTests: false
                ).gate(lastImportStart: nil)
            ),
            (
                "-UITestSeed",
                DedupeLaunch.release(
                    choice: .inMemory(seed: true), opened: .sampleData,
                    arguments: ["Dokumentum", "-UITestSeed", "YES"],
                    isRunningTests: false
                ).gate(lastImportStart: nil)
            ),
            (
                "a test run",
                DedupeLaunch.release(
                    choice: .inMemory(seed: false), opened: .inMemory, arguments: ["Dokumentum"], isRunningTests: true
                ).gate(lastImportStart: nil)
            ),
        ]
        for (name, gate) in gates {
            let store = try TemporaryStore()
            defer { store.remove() }
            try store.seed(Self.early(.file))
            #expect(gate.mode == .never, "\(name)")
            #expect(!gate.holdsRelink, "\(name)")
            let run = try await CheckedRepair.run(store, dedupe: gate, sightings: nil)
            #expect(run.plan.operations == [.relink(blob: uuid(10), to: uuid(1))], "\(name)")
            #expect(run.report.relinkWaiting == 0, "\(name)")
        }
    }

    /// T9 (pklnx/dokumentum-legacy#416, B1 of the second review of pklnx/dokumentum-legacy#417): a `-UITest*` argument that leaves the CloudKit choice on the synced
    /// file (every such argument in Release, `-UITestSeed` included, since Release ignores it) gives no mode, so the
    /// dedupe is `.never` and no sightings are kept; pass 4 still holds there, whether the store opened as CloudKit (the
    /// mirroring running) or locally. With no sightings store nothing is ever released on such a launch.
    /// *Counter-proof:* the hold from `decided == .never` (the formula before this fix) links in every case.
    @Test(
        arguments: [ArchiveStore.OpenedStore.cloudKit, .local], ["-UITestToday", "-UITestSyncStatus", "-UITestSeed"])
    func aUITestArgumentOnTheSyncedFileHolds(opened: ArchiveStore.OpenedStore, argument: String) async throws {
        let launch = Self.cloudKitChoice(opened: opened, arguments: ["Dokumentum", argument, "YES"])
        #expect(launch.decided == nil)
        #expect(!launch.keepsSightings)
        let gate = launch.gate(lastImportStart: repairTime)
        #expect(gate.holdsRelink)
        #expect(gate.relinkMode == .importGate)
        let store = try TemporaryStore()
        defer { store.remove() }
        try store.seed(Self.early(.file))
        let run = try await CheckedRepair.run(store, dedupe: gate, sightings: nil)
        #expect(run.plan.isEmpty, "a -UITest* launch on the synced file linked an early blob")
        #expect(run.report.relinkWaiting == 1)
    }

    private func counts(orphans: BlobKind? = nil, doubles: BlobKind? = nil) -> RepairCounts {
        var counts = RepairCounts()
        switch orphans {
        case .file: counts.orphanFiles = 1
        case .thumbnail: counts.orphanThumbnails = 1
        case .text: counts.orphanTexts = 1
        case nil: break
        }
        switch doubles {
        case .file: counts.documentsWithTwoFiles = 1
        case .thumbnail: counts.documentsWithTwoThumbnails = 1
        case .text: counts.documentsWithTwoTexts = 1
        case nil: break
        }
        return counts
    }
}
