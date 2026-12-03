import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Pass 4's sightings on a store (pklnx/dokumentum-legacy#408; review N2 of the plan): kept across a relaunch, bound to the store identifier, none
/// without one (so `.importGate` never relinks there), written only when they change, and apart from the dedupe's.
struct RelinkSightingsTests {
    static let settle = DedupeGate.standardSettle
    static let day: TimeInterval = 24 * 60 * 60

    static func cloudKit(_ start: Date?) -> DedupeGate {
        DedupeGate(mode: .importGate, lastImportStart: start, settle: settle, cloudKitAllowed: true)
    }

    /// A store with Y (without a file) and an unlinked file of Y's `id`, and a defaults suite of the test's own.
    struct Fixture {
        let store: TemporaryStore
        let defaults = TestDefaultsSuite(topic: "RelinkSightings")

        init() throws {
            store = try TemporaryStore()
            try store.seed(RepairSnapshot(documents: [document(1)], blobs: [blob(.file, 10, documentID: 1)]))
        }

        func sightings(_ identifier: String? = "store-A") -> DedupeSightings {
            DedupeSightings(defaultsSuite: defaults.name, storeIdentifier: identifier)
        }

        /// One run through a new `RepairRunner` (as after a relaunch), at `now`.
        func run(_ gate: DedupeGate, now: Date, sightings: DedupeSightings) async throws -> RepairReport {
            try await store.repair(dedupe: gate, now: now, sightings: sightings)
        }

        func linked() throws -> Bool {
            try store.full().blobs.first { $0.instanceID == uuid(10) }?.linkedDocumentInstanceID == uuid(1)
        }

        func remove() {
            store.remove()
            defaults.remove()
        }
    }

    /// The wait survives a relaunch: a new runner on the same suite reads the sighting back, and an import the settle
    /// length after it releases the blob. *Counter-proof:* the relink map stored under `dedupeSightings` (the dedupe's
    /// write of the same run replaces it, and the blob waits again).
    @Test func aRelaunchKeepsTheWait() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let t0 = repairTime
        let first = try await fixture.run(Self.cloudKit(t0), now: t0, sightings: fixture.sightings())
        #expect(first.relinkWaiting == 1)
        #expect(fixture.sightings().relinkAll[uuid(10)]?.firstSeen == t0)
        let late = t0.addingTimeInterval(Self.settle + Self.day)
        let report = try await fixture.run(
            Self.cloudKit(t0.addingTimeInterval(Self.settle)), now: late, sightings: fixture.sightings())
        #expect(report.plan.operations == [.relink(blob: uuid(10), to: uuid(1))])
        #expect(try fixture.linked())
    }

    /// The wait survives a second container on the same file (review N3 of pklnx/dokumentum-legacy#414): the row identities and the link
    /// identities read through another `ModelContainer` are the same encodings, so the sighting of the first releases
    /// the blob in the second. Both the wait and fix A rest on that. *Counter-proof:* a `DedupeKey` encoding that differs
    /// per read (nothing is ever released).
    @Test func aSecondContainerOnTheSameFileKeepsTheWait() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        // A copy of Y's `id` with its own file, so the rows and the links of the `id` are not empty.
        try fixture.store.seed(
            RepairSnapshot(
                documents: [document(2, id: 1001)], blobs: [blob(.file, 20, documentID: 1, linkedTo: 2)]))
        let t0 = repairTime
        let first = try await fixture.run(Self.cloudKit(t0), now: t0, sightings: fixture.sightings())
        #expect(first.plan.isEmpty)
        let rowsFirst = try DedupeStore.rows(in: fixture.store.container)
        let second = try TestSupport.makeContainerOnDisk(at: fixture.store.folder.appending(path: "Repair.store"))
        let rowsSecond = try DedupeStore.rows(in: second)
        #expect(rowsFirst.map(\.key.encoded).sorted() == rowsSecond.map(\.key.encoded).sorted())
        let links = { (rows: [DedupeRow]) in DedupeStore.links(of: rows).values.flatMap(\.values).sorted() }
        #expect(links(rowsFirst) == links(rowsSecond))
        #expect(!links(rowsFirst).isEmpty)
        let late = t0.addingTimeInterval(Self.settle + Self.day)
        let report = try #require(
            await RepairRunner(modelContainer: second, clock: { late }, sightings: fixture.sightings()).run(
                hasCompletedImport: true, dedupe: Self.cloudKit(t0.addingTimeInterval(Self.settle))))
        #expect(report.plan.operations == [.relink(blob: uuid(10), to: uuid(1))])
    }

    /// The relink sightings belong to the store they were taken on: another store identifier reads none, and its run
    /// starts the wait again. *Counter-proof:* no identifier check on `relinkAll` (the other store links at once).
    @Test func anotherStoresSightingsAreNotRead() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let t0 = repairTime
        _ = try await fixture.run(Self.cloudKit(t0), now: t0, sightings: fixture.sightings("store-A"))
        #expect(fixture.sightings("store-B").relinkAll.isEmpty)
        let late = t0.addingTimeInterval(Self.settle + Self.day)
        let report = try await fixture.run(
            Self.cloudKit(t0.addingTimeInterval(Self.settle)), now: late, sightings: fixture.sightings("store-B"))
        #expect(report.plan.isEmpty, "a sighting of another store released the blob")
        #expect(fixture.sightings("store-B").relinkAll[uuid(10)]?.firstSeen == late)
        #expect(fixture.sightings("store-A").relinkAll.isEmpty, "the old store's sightings were not replaced")
    }

    /// Without a store identifier no relink sighting is read back, so `.importGate` never relinks, however late the
    /// import (as the dedupe never deletes there).
    @Test func withoutAStoreIdentifierNothingIsRelinked() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let t0 = repairTime
        for step in 0..<3 {
            let now = t0.addingTimeInterval(Double(step) * (Self.settle + Self.day))
            let report = try await fixture.run(Self.cloudKit(now), now: now, sightings: fixture.sightings(nil))
            #expect(report.plan.isEmpty)
        }
        #expect(try !fixture.linked())
        // Neither does a run without a sightings store at all.
        let late = t0.addingTimeInterval(9 * (Self.settle + Self.day))
        let report = try await fixture.store.repair(dedupe: Self.cloudKit(late), now: late, sightings: nil)
        #expect(report.plan.isEmpty)
        #expect(report.relinkWaiting == 1)
    }

    /// The map is written only when it changes: a second run with the same blob writes nothing (a marker the reader
    /// ignores stays in the stored value). *Counter-proof:* writing every run (the marker is gone).
    @Test func theMapIsWrittenOnlyWhenItChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let t0 = repairTime
        _ = try await fixture.run(Self.cloudKit(nil), now: t0, sightings: fixture.sightings())
        let defaults = try #require(UserDefaults(suiteName: fixture.defaults.name))
        var value = try #require(defaults.dictionary(forKey: DedupeSightings.relinkDefaultsKey))
        value["marker"] = true
        defaults.set(value, forKey: DedupeSightings.relinkDefaultsKey)
        _ = try await fixture.run(
            Self.cloudKit(nil), now: t0.addingTimeInterval(Self.day), sightings: fixture.sightings())
        let after = try #require(defaults.dictionary(forKey: DedupeSightings.relinkDefaultsKey))
        #expect(after["marker"] as? Bool == true, "an unchanged map was written again")
    }

    /// Each map is written alone: a relink write leaves the dedupe's sightings as they were, and a dedupe write the
    /// relink map. *Counter-proof:* `replaceRelink` writing under `defaultsKey` (the dedupe's entry changes).
    @Test func theTwoMapsAreKeptApart() {
        let suite = TestDefaultsSuite(topic: "RelinkSightings")
        defer { suite.remove() }
        let sightings = DedupeSightings(defaultsSuite: suite.name, storeIdentifier: "store-A")
        let dedupe = [uuid(1): DedupeSighting(fingerprint: "d", firstSeen: repairTime)]
        let relink = [uuid(10): DedupeSighting(fingerprint: "r", firstSeen: repairTime.addingTimeInterval(1))]
        sightings.replace(with: dedupe)
        sightings.replaceRelink(with: relink)
        #expect(sightings.all == dedupe)
        #expect(sightings.relinkAll == relink)
        sightings.replace(with: [:])
        #expect(sightings.relinkAll == relink)
        sightings.replaceRelink(with: [:])
        #expect(sightings.all.isEmpty)
        #expect(sightings.storedRelink.storeIdentifier == "store-A")
        #expect(sightings.storedRelink.sightings.isEmpty)
    }
}
