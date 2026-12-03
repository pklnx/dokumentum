import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// The settle of pass 6 on a store, with its sightings (#32, part 3c, pklnx/dokumentum-legacy#363; plan rev 4 on #38, 1.3 and 4.3): the
/// first sighting deletes nothing, an import that started the settle length later releases the group, a local store
/// deletes at once, and any change of a row of the group starts the settle again. The sightings live in a defaults suite
/// of the test's own, bound to a store identifier of the test's own.
struct DedupeSettleStoreTests {
    static let settle = DedupeGate.standardSettle
    static let day: TimeInterval = 24 * 60 * 60
    /// The CloudKit gate with the switch on, and the import start `start`.
    static func cloudKit(_ start: Date?) -> DedupeGate {
        DedupeGate(mode: .importGate, lastImportStart: start, settle: settle, cloudKitAllowed: true)
    }

    /// K and K2 share instance 1 (K2 holds other notes, so it is deferred and stays); L, instance 2, goes against K; S,
    /// instance 3, holds another title, so it is deferred and stays (`DedupeApplierTests.group`). The plan deletes L.
    static let group = DedupeApplierTests.group

    /// A suite of the test's own; `remove()` in a `defer`.
    struct Suite {
        private let defaults = TestDefaultsSuite(topic: "DedupeSightings")
        var name: String { defaults.name }
        func sightings(_ store: String? = "store-A") -> DedupeSightings {
            DedupeSightings(defaultsSuite: name, storeIdentifier: store)
        }
        func remove() { defaults.remove() }
    }

    /// The first run only sights the group; a later import that started one second short of the settle after that
    /// sighting holds it, one that started the settle length after releases it. Each run reads the sightings back from
    /// the defaults (a new value, as after a relaunch). *Counter-proofs:* no settle (the gate's mode passed as `.noGate`)
    /// deletes in the first run; comparing the settle with the run's time instead of the import start deletes in the
    /// second run.
    @Test func theFirstRunDeletesNothingAndAnImportTheSettleLaterReleasesTheGroup() throws {
        let store = try DedupeStoreFixture()
        let suite = Suite()
        defer {
            store.remove()
            suite.remove()
        }
        let id = UUID()
        let keys = try store.insert(Self.group, id: id)
        let t0 = dedupeTime

        let first = try store.run(Self.cloudKit(nil), now: t0, sightings: suite.sightings())
        #expect(first.dedupe.applied.isEmpty)
        #expect(first.dedupe.counts.settling == 1)
        #expect(first.saves == 0)
        #expect(suite.sightings().all[id]?.firstSeen == t0)

        let late = t0.addingTimeInterval(Self.settle + Self.day)
        let early = try store.run(
            Self.cloudKit(t0.addingTimeInterval(Self.settle - 1)), now: late, sightings: suite.sightings())
        #expect(early.dedupe.applied.isEmpty, "an import one second short of the settle released the group")
        #expect(early.dedupe.counts.settling == 1)
        #expect(suite.sightings().all[id]?.firstSeen == t0, "an unchanged group kept its first sighting")

        let released = try store.run(
            Self.cloudKit(t0.addingTimeInterval(Self.settle)), now: late, sightings: suite.sightings())
        #expect(released.dedupe.applied.map(\.loser.id) == [keys["L"]])
        #expect(released.dedupe.counts.settling == 0)
        #expect(try !store.keys().contains(try #require(keys["L"])))

        // The deleted group is planned no more: the next run drops its sighting.
        let after = try store.run(Self.cloudKit(late), now: late, sightings: suite.sightings())
        #expect(after.dedupe.applied.isEmpty)
        #expect(after.saves == 0)
        #expect(suite.sightings().all.isEmpty)
    }

    /// A local store (`.noGate`) deletes at once, on the first sighting.
    @Test func aLocalStoreDeletesAtOnce() throws {
        let store = try DedupeStoreFixture()
        let suite = Suite()
        defer {
            store.remove()
            suite.remove()
        }
        let keys = try store.insert(Self.group)
        let report = try store.run(DedupeGate(mode: .noGate), sightings: suite.sightings())
        #expect(report.dedupe.applied.map(\.loser.id) == [keys["L"]])
        #expect(report.dedupe.counts.settling == 0)
    }

    enum Edit: String, CaseIterable, CustomTestStringConvertible {
        case loser, keeper, sibling
        var testDescription: String { rawValue }

        /// A change that keeps the plan (L still goes against K) but changes the group's fingerprint.
        func apply(to store: DedupeStoreFixture, keys: [String: PersistentIdentifier]) throws {
            switch self {
            case .loser:
                // `createdAt` is read by no decision (`DedupeFieldRules`), but it is part of the group as this device
                // sees it.
                try store.edit(try #require(keys["L"])) { document, _ in
                    document.createdAt = dedupeStart.addingTimeInterval(-60)
                }
            case .keeper:
                try store.edit(try #require(keys["K"])) { document, _ in
                    document.createdAt = dedupeStart.addingTimeInterval(-60)
                }
            case .sibling:
                try store.edit(try #require(keys["S"])) { document, _ in document.notes = "Neu" }
            }
        }
    }

    /// An edit of the loser, of the keeper or of a sibling a day after the first sighting starts the settle again: an
    /// import the settle length after the first sighting no longer releases the group, one the settle length after the
    /// second does. *Counter-proof:* one fingerprint for every group (no restart) deletes L at the first import.
    @Test(arguments: Edit.allCases)
    func anEditOfAnyRowStartsTheSettleAgain(edit: Edit) throws {
        let store = try DedupeStoreFixture()
        let suite = Suite()
        defer {
            store.remove()
            suite.remove()
        }
        let id = UUID()
        let keys = try store.insert(Self.group, id: id)
        let t0 = dedupeTime
        _ = try store.run(Self.cloudKit(nil), now: t0, sightings: suite.sightings())
        let before = try #require(suite.sightings().all[id])

        try edit.apply(to: store, keys: keys)
        let t1 = t0.addingTimeInterval(Self.day)
        let sighted = try store.run(Self.cloudKit(nil), now: t1, sightings: suite.sightings())
        #expect(sighted.dedupe.counts.settling == 1, "the edit changed the plan, not only the group")
        let after = try #require(suite.sightings().all[id])
        #expect(after.fingerprint != before.fingerprint)
        #expect(after.firstSeen == t1)

        let late = t1.addingTimeInterval(Self.settle + Self.day)
        let held = try store.run(
            Self.cloudKit(t0.addingTimeInterval(Self.settle)), now: late, sightings: suite.sightings())
        #expect(held.dedupe.applied.isEmpty, "the import the settle after the first sighting released the group")
        let released = try store.run(
            Self.cloudKit(t1.addingTimeInterval(Self.settle)), now: late, sightings: suite.sightings())
        #expect(released.dedupe.applied.map(\.loser.id) == [keys["L"]])
    }

    /// A link that moves restarts the settle (pklnx/dokumentum-legacy#408, fix A), for every kind: two settled copies K ≺ L, each with its own
    /// blobs; another context swaps their files, thumbnails or texts. The snapshots hold the same kinds, but the blobs'
    /// identities moved, so an import that would have released the group holds it, and the sighting is renewed.
    /// *Counter-proofs:* the fingerprint without the identities (`DedupePass` passes no `links`): L goes at the first
    /// import, every kind; Core reading only the file's identity (review B3 of pklnx/dokumentum-legacy#414): the thumbnail and text cases fail.
    @Test(arguments: BlobKind.allCases)
    func aMovedLinkStartsTheSettleAgain(kind: BlobKind) throws {
        let store = try DedupeStoreFixture()
        let suite = Suite()
        defer {
            store.remove()
            suite.remove()
        }
        let id = UUID()
        let keys = try store.insert([DedupeSpec("K", token: 1), DedupeSpec("L", instance: 2, token: 1)], id: id)
        let t0 = dedupeTime
        _ = try store.run(Self.cloudKit(nil), now: t0, sightings: suite.sightings())
        let before = try #require(suite.sightings().all[id])

        let context = ModelContext(store.container)
        let documents = try context.fetch(FetchDescriptor<Document>())
        let k = try #require(documents.first { $0.persistentModelID == keys["K"] })
        let l = try #require(documents.first { $0.persistentModelID == keys["L"] })
        switch kind {
        case .file:
            let (blobK, blobL) = (k.file, l.file)
            (k.file, l.file) = (nil, nil)
            (k.file, l.file) = (blobL, blobK)
        case .thumbnail:
            let (blobK, blobL) = (k.thumbnail, l.thumbnail)
            (k.thumbnail, l.thumbnail) = (nil, nil)
            (k.thumbnail, l.thumbnail) = (blobL, blobK)
        case .text:
            let (blobK, blobL) = (k.text, l.text)
            (k.text, l.text) = (nil, nil)
            (k.text, l.text) = (blobL, blobK)
        }
        try context.save()
        let rows = try DedupeStore.rows(in: store.container)
        #expect(Set(rows.map(\.snapshot.linkedBlobs)) == [[.file, .thumbnail, .text]], "the kinds stay")

        let t1 = t0.addingTimeInterval(Self.day)
        let late = t1.addingTimeInterval(Self.settle + Self.day)
        let held = try store.run(
            Self.cloudKit(t0.addingTimeInterval(Self.settle)), now: late, sightings: suite.sightings())
        #expect(held.dedupe.applied.isEmpty, "a moved link did not restart the settle")
        let after = try #require(suite.sightings().all[id])
        #expect(after.fingerprint != before.fingerprint)
        #expect(after.firstSeen == late)
        let released = try store.run(
            Self.cloudKit(late.addingTimeInterval(Self.settle)), now: late.addingTimeInterval(Self.settle + Self.day),
            sightings: suite.sightings())
        #expect(released.dedupe.applied.map(\.loser.id) == [keys["L"]])
    }

    // MARK: The sightings

    /// The sightings are one per group, keyed by the group's `id`, with the SHA-256 of its canonical text (64 hex
    /// characters, `DedupeStore.fingerprint`) and the first sighting.
    @Test func oneSightingPerGroupByIdAndFingerprint() throws {
        let store = try DedupeStoreFixture()
        let suite = Suite()
        defer {
            store.remove()
            suite.remove()
        }
        let (first, second) = (UUID(), UUID())
        try store.insert(Self.group, id: first)
        try store.insert([DedupeSpec("K", token: 1), DedupeSpec("L", token: 2)], id: second)
        _ = try store.run(Self.cloudKit(nil), sightings: suite.sightings())

        let stored = suite.sightings().stored
        #expect(stored.storeIdentifier == "store-A")
        #expect(Set(stored.sightings.keys) == [first, second])
        let rows = try DedupeStore.rows(in: store.container)
        let outcome = DedupePlanner.plan(rows.map(\.snapshot))
        for id in [first, second] {
            let group = rows.filter { $0.group == id }.map(\.snapshot)
            let keys = Set(group.map(\.key))
            let operations = outcome.plan.operations.filter { keys.contains($0.loser) }
            let expected = DedupeStore.fingerprint(
                rows: group, operations: operations,
                links: DedupeStore.links(of: rows.filter { $0.group == id }))
            #expect(stored.sightings[id]?.fingerprint == expected)
            #expect(expected.count == 64)
            #expect(stored.sightings[id]?.firstSeen == dedupeTime)
        }
    }

    /// The sightings belong to the store they were taken on. With another store identifier (a new store file)
    /// none is read back: the settle starts again, and the run's write replaces the old ones. *Counter-proof:* reading
    /// the sightings whatever store they belong to releases the group at the first import.
    @Test func theSightingsAreClearedWhenTheStoreIdentifierChanges() throws {
        let store = try DedupeStoreFixture()
        let suite = Suite()
        defer {
            store.remove()
            suite.remove()
        }
        let id = UUID()
        try store.insert(Self.group, id: id)
        let t0 = dedupeTime
        _ = try store.run(Self.cloudKit(nil), now: t0, sightings: suite.sightings("store-A"))
        #expect(suite.sightings("store-A").all[id]?.firstSeen == t0)
        #expect(suite.sightings("store-B").all.isEmpty)

        let late = t0.addingTimeInterval(Self.settle + Self.day)
        let report = try store.run(
            Self.cloudKit(t0.addingTimeInterval(Self.settle)), now: late, sightings: suite.sightings("store-B"))
        #expect(report.dedupe.applied.isEmpty, "a sighting of another store released the group")
        #expect(suite.sightings("store-B").all[id]?.firstSeen == late)
        #expect(suite.sightings("store-A").all.isEmpty, "the old store's sightings were not replaced")
        #expect(suite.sightings().stored.storeIdentifier == "store-B")
    }

    /// Without a store identifier no sighting is read back, so `.importGate` holds every group for good (no import
    /// counts without one either), and `.noGate` still deletes.
    @Test func withoutAStoreIdentifierNoSightingIsReadBack() throws {
        let suite = Suite()
        defer { suite.remove() }
        let sightings = suite.sightings(nil)
        let id = UUID()
        sightings.replace(with: [id: DedupeSighting(fingerprint: "f", firstSeen: dedupeStart)])
        #expect(sightings.all.isEmpty)
        #expect(sightings.stored.sightings[id]?.fingerprint == "f")
        #expect(sightings.stored.storeIdentifier == nil)
    }

    /// A run in which pass 6 does not run (an earlier pass writes) does not touch the sightings: an empty plan would
    /// drop every one of them (pklnx/dokumentum-legacy#363, from the second review of pklnx/dokumentum-legacy#367). *Counter-proof:* calling the settle with no groups
    /// in such a run, and writing its sightings, empties them.
    @Test func aRunWithoutPassSixKeepsTheSightings() throws {
        let store = try DedupeStoreFixture()
        let suite = Suite()
        defer {
            store.remove()
            suite.remove()
        }
        let id = UUID()
        try store.insert(Self.group, id: id)
        _ = try store.run(Self.cloudKit(nil), sightings: suite.sightings())
        let before = suite.sightings().all
        #expect(before[id] != nil)
        // Two live tags of one name: pass 2 merges them, so pass 6 does not run.
        let context = ModelContext(store.container)
        context.insert(DokumentumCore.Tag(name: "Haus", createdAt: dedupeStart))
        context.insert(DokumentumCore.Tag(name: "Haus", createdAt: dedupeStart.addingTimeInterval(1)))
        try context.save()

        let report = try store.run(
            Self.cloudKit(nil), now: dedupeTime.addingTimeInterval(Self.day), sightings: suite.sightings())
        #expect(!report.dedupe.ran)
        #expect(suite.sightings().all == before)
    }

    /// A damaged entry is skipped; the rest still reads.
    @Test func aDamagedEntryIsSkipped() throws {
        let suite = Suite()
        defer { suite.remove() }
        let defaults = try #require(UserDefaults(suiteName: suite.name))
        let id = UUID()
        defaults.set(
            [
                "storeIdentifier": "store-A",
                "sightings": [
                    ["id": "not a uuid", "fingerprint": "f", "firstSeen": dedupeStart],
                    ["id": id.uuidString, "fingerprint": 7, "firstSeen": dedupeStart],
                    ["id": id.uuidString, "fingerprint": "g", "firstSeen": dedupeStart],
                ],
            ] as [String: Any], forKey: DedupeSightings.defaultsKey)
        #expect(suite.sightings().all == [id: DedupeSighting(fingerprint: "g", firstSeen: dedupeStart)])
    }

    /// An `id` stored twice (only a damaged value holds it) keeps its latest sighting, in either order: a later one only
    /// delays (pklnx/dokumentum-legacy#363, N5 of the second review of pklnx/dokumentum-legacy#384). *Counter-proofs:* keeping the first entry read fails the second
    /// order; keeping the last entry read fails the first.
    @Test(arguments: [false, true])
    func anIdStoredTwiceKeepsItsLatestSighting(laterFirst: Bool) throws {
        let suite = Suite()
        defer { suite.remove() }
        let defaults = try #require(UserDefaults(suiteName: suite.name))
        let id = UUID()
        let later = dedupeStart.addingTimeInterval(Self.day)
        let entries: [[String: Any]] = [
            ["id": id.uuidString, "fingerprint": "early", "firstSeen": dedupeStart],
            ["id": id.uuidString, "fingerprint": "late", "firstSeen": later],
        ]
        defaults.set(
            ["storeIdentifier": "store-A", "sightings": laterFirst ? Array(entries.reversed()) : entries]
                as [String: Any],
            forKey: DedupeSightings.defaultsKey)
        #expect(suite.sightings().all == [id: DedupeSighting(fingerprint: "late", firstSeen: later)])
    }

    /// The sightings are written right after the settle, before any delete (pklnx/dokumentum-legacy#363, N2 of the reviews of pklnx/dokumentum-legacy#384): when the
    /// delete context has read the released group (the bytes step's hook, before the delete and its save), the defaults
    /// already hold the group's sighting. *Counter-proof:* writing the sightings at the end of the pass leaves the hook
    /// with none.
    @Test func theSightingsAreWrittenBeforeAnyDelete() throws {
        let store = try DedupeStoreFixture()
        let suite = Suite()
        defer {
            store.remove()
            suite.remove()
        }
        let id = UUID()
        let keys = try store.insert(Self.group, id: id)
        let sightings = suite.sightings()
        let seen = Mutex<[UUID: DedupeSighting]?>(nil)
        let hooks = DedupePass.Hooks(beforeBytes: { _ in seen.withLock { $0 = sightings.all } })

        let report = try store.run(DedupeGate(mode: .noGate), sightings: sightings, hooks: hooks)
        #expect(report.dedupe.applied.map(\.loser.id) == [keys["L"]])
        let atTheBytesStep = try #require(seen.withLock { $0 }, "the bytes step was not reached")
        #expect(atTheBytesStep[id]?.firstSeen == dedupeTime, "the sighting was not stored before the deletes")
    }

    /// A run while the clock is set back by more than the settle only delays (pklnx/dokumentum-legacy#363, N3 of the second review of pklnx/dokumentum-legacy#384;
    /// the coordinator's decision): the group's fingerprint is unchanged, so the later of the stored and the clamped
    /// sighting is stored. A sighting at t0, one run with the clock 30 days behind, and at t0 + 1 day an import that
    /// started then does not release the group; one that started the settle length after t0 does. *Counter-proof:*
    /// storing the clamped sighting, as before, deletes L at t0 + 1 day.
    @Test func aRunWhileTheClockIsBehindOnlyDelays() throws {
        let store = try DedupeStoreFixture()
        let suite = Suite()
        defer {
            store.remove()
            suite.remove()
        }
        let id = UUID()
        let keys = try store.insert(Self.group, id: id)
        let t0 = dedupeTime
        _ = try store.run(Self.cloudKit(nil), now: t0, sightings: suite.sightings())

        let behind = try store.run(
            Self.cloudKit(nil), now: t0.addingTimeInterval(-30 * Self.day), sightings: suite.sightings())
        #expect(behind.dedupe.applied.isEmpty)
        #expect(behind.dedupe.counts.settling == 1)
        #expect(
            suite.sightings().all[id]?.firstSeen == t0, "the run while the clock was behind moved the sighting back")

        let t1 = t0.addingTimeInterval(Self.day)
        let next = try store.run(Self.cloudKit(t1), now: t1, sightings: suite.sightings())
        #expect(next.dedupe.applied.isEmpty, "an import a day after the sighting released the group")
        #expect(try store.keys().contains(try #require(keys["L"])))

        let late = t0.addingTimeInterval(Self.settle + Self.day)
        let released = try store.run(
            Self.cloudKit(t0.addingTimeInterval(Self.settle)), now: late, sightings: suite.sightings())
        #expect(released.dedupe.applied.map(\.loser.id) == [keys["L"]])
    }
}

/// Which launches may delete (pklnx/dokumentum-legacy#363; plan rev 4 on #38, 1.3 and 4.3): the mode comes from `TrashPurgeMode.decide`,
/// never from "the store is on disk", and the CloudKit switch is a constant `false` in a Release build. Each case runs
/// pass 6 on a store with a gate that would release the group at once if the mode let it (a settle of zero, an import
/// that started at the run's time).
struct DedupeLaunchTests {
    struct Case: CustomTestStringConvertible, Sendable {
        var name: String
        var choice: StoreChoice
        var opened: ArchiveStore.OpenedStore
        var arguments = ["Dokumentum"]
        var isRunningTests = false
        var cloudKitAllowed = true
        var imported = true
        var deletes: Bool
        /// Pass 4 links nothing (pklnx/dokumentum-legacy#416): only a CloudKit choice opened locally.
        var holdsRelink = false
        var testDescription: String { name }
    }

    static let cases: [Case] = [
        Case(name: "a local store", choice: .local, opened: .local, deletes: true),
        Case(name: "the local fallback of a local choice", choice: .local, opened: .localFallback, deletes: true),
        Case(name: "CloudKit after an import, the switch on", choice: .cloudKit, opened: .cloudKit, deletes: true),
        Case(
            name: "CloudKit, the switch off", choice: .cloudKit, opened: .cloudKit, cloudKitAllowed: false,
            deletes: false),
        Case(
            name: "CloudKit before a successful import", choice: .cloudKit, opened: .cloudKit, imported: false,
            deletes: false),
        Case(
            name: "a CloudKit choice opened locally (never)", choice: .cloudKit, opened: .local, deletes: false,
            holdsRelink: true),
        Case(
            name: "the local fallback of a CloudKit choice", choice: .cloudKit, opened: .localFallback, deletes: false),
        Case(
            name: "-UITestLocalStore on disk", choice: .local, opened: .local,
            arguments: ["Dokumentum", "-UITestLocalStore", "YES"], deletes: false),
        Case(name: "a test run", choice: .local, opened: .local, isRunningTests: true, deletes: false),
        Case(
            name: "-UITestToday on the synced file opened as CloudKit", choice: .cloudKit, opened: .cloudKit,
            arguments: ["Dokumentum", "-UITestToday", "YES"], deletes: false, holdsRelink: true),
        Case(
            name: "-UITestToday on the synced file opened locally", choice: .cloudKit, opened: .local,
            arguments: ["Dokumentum", "-UITestToday", "YES"], deletes: false, holdsRelink: true),
        Case(name: "an in-memory store", choice: .inMemory(seed: false), opened: .inMemory, deletes: false),
    ]

    /// *Counter-proof:* deciding the mode from "on disk" (`.noGate` for every choice on disk) deletes on the
    /// `-UITestLocalStore` launch, in the test run and on the CloudKit choice opened locally. The hold (pklnx/dokumentum-legacy#416) is set on
    /// the synced file whenever its mode is not `.importGate` (a CloudKit choice opened locally, and a `-UITest*`
    /// launch that leaves the CloudKit choice on the synced file), on the launch and on its gate. *Counter-proofs:* the
    /// hold on every `opened != .cloudKit` fails the fallback's row; the hold from `decided == .never` (before the fix
    /// of B1 of the second review of pklnx/dokumentum-legacy#417) fails both `-UITestToday` rows; the hold on every choice on disk fails the
    /// `-UITestLocalStore` row; `gate(lastImportStart:)` dropping the field fails the three holding rows.
    @Test(arguments: cases)
    func onlyALaunchWhoseModeDeletesDeletes(launchCase: Case) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([DedupeSpec("K", token: 1), DedupeSpec("L", token: 2)])
        let launch = DedupeLaunch(
            choice: launchCase.choice, opened: launchCase.opened, arguments: launchCase.arguments,
            isRunningTests: launchCase.isRunningTests, settle: 0, cloudKitAllowed: launchCase.cloudKitAllowed)
        let report = try store.run(launch.gate(lastImportStart: launchCase.imported ? dedupeTime : nil))
        #expect(report.dedupe.applied.count == (launchCase.deletes ? 1 : 0))
        #expect(try store.keys().count == (launchCase.deletes ? 1 : 2))
        #expect(launch.keepsSightings == (launch.decided != nil))
        #expect(launch.holdsRelink == launchCase.holdsRelink)
        #expect(launch.gate(lastImportStart: nil).holdsRelink == launchCase.holdsRelink)
    }

    /// No Release build deletes on a CloudKit store until part 3e: the switch is the constant `false`, the Release
    /// launch takes it whatever arguments it is given, and its gate deletes nothing even at a settle of zero after an
    /// import. *Counter-proof:* `cloudKitAllowedInRelease = true` fails every expectation here.
    @Test func noReleaseBuildDeletesOnACloudKitStore() throws {
        #expect(DedupeGate.cloudKitAllowedInRelease == false)
        let launch = DedupeLaunch.release(
            choice: .cloudKit, opened: .cloudKit,
            arguments: ["Dokumentum", "-DedupeOnCloudKit", "-DedupeSettleMinutes", "1"], isRunningTests: false)
        #expect(launch.mode == .importGate)
        #expect(launch.cloudKitAllowed == false)
        #expect(launch.settle == DedupeGate.standardSettle)

        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([DedupeSpec("K", token: 1), DedupeSpec("L", token: 2)])
        var gate = launch.gate(lastImportStart: dedupeTime)
        gate.settle = 0
        #expect(gate.effectiveMode == .never)
        let report = try store.run(gate)
        #expect(report.dedupe.applied.isEmpty)
        #expect(report.dedupe.mode == .never)
        #expect(try store.keys().count == 2)
    }

    /// A launch with no mode deletes nothing and keeps no sightings.
    /// N2 of the second review of pklnx/dokumentum-legacy#417: the hold turns only `.never` into `.importGate` for pass 4. A hand-built gate
    /// with the field set keeps `.noGate` and `.importGate` (with its import start) as they are. *Counter-proof:*
    /// `relinkMode { holdsRelink ? .importGate : mode }` fails the `.noGate` line.
    @Test func theHoldChangesOnlyNever() {
        let start = dedupeTime
        #expect(DedupeGate(mode: .noGate, lastImportStart: start, holdsRelink: true).relinkMode == .noGate)
        let cloudKit = DedupeGate(mode: .importGate, lastImportStart: start, holdsRelink: true)
        #expect(cloudKit.relinkMode == .importGate)
        #expect(cloudKit.relinkImportStart == start)
        let hold = DedupeGate(mode: .never, lastImportStart: start, holdsRelink: true)
        #expect(hold.relinkMode == .importGate)
        #expect(hold.relinkImportStart == nil)
        #expect(DedupeGate(mode: .never, lastImportStart: start).relinkMode == .never)
    }

    @Test func aLaunchWithoutAModeIsNever() {
        #expect(DedupeLaunch.none.mode == .never)
        #expect(!DedupeLaunch.none.keepsSightings)
        #expect(
            DedupeLaunch.none.gate(lastImportStart: dedupeTime) == DedupeGate(mode: .never, lastImportStart: dedupeTime)
        )
    }
}
