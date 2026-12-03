import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData
import Testing

/// A pass that fails is logged and skipped; the run goes on with the next pass, so one bad record does not stop
/// every later repair (review A of pklnx/dokumentum-legacy#56, N2).
struct RepairFailureTests {
    private struct Planted: Error {}

    @Test func aFailingPassIsSkippedAndTheNextPassesRun() throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        try store.seed(
            RepairSnapshot(
                documents: [document(1, correspondent: 10)],
                metadata: [
                    correspondent(10, "Old", mergedInto: 11), correspondent(11, "New"), tag(20, "A"), tag(21, "a"),
                ],
                blobs: [blob(.text, 30, documentID: 1)]))

        let report = try RepairRun.perform(
            in: store.container, now: repairTime, hasCompletedImport: true, dedupe: .never, sightings: nil
        ) { pass, _ in
            if pass == .repoint { throw Planted() }
        }
        #expect(report.failed == [.repoint])
        #expect(report.passes.map(\.pass) == [.merge, .relink], "\(report.passes)")
        let after = try store.full()
        #expect(after.document(1)?.correspondent == uuid(10), "the failed pass changed nothing")
        #expect(after.record(21)?.isLive == false)
        #expect(after.blob(30)?.linkedDocumentInstanceID == uuid(1))
    }

    /// Two correspondents share an `instanceID` and their `id` (a copied record, as the importer makes it): the pass's
    /// check and its write meet the same record, the pick (pklnx/dokumentum-legacy#331), and the run completes, in both insertion orders
    /// (`CopyTokens.picked`, named tokens: B1 of the second review of PR pklnx/dokumentum-legacy#454, the model's random tokens made this a coin
    /// flip; counter-proof: the copy with its own `id`, as before, fails with the copy as the pick, since tombstone 10's
    /// `mergedIntoID` names the hidden row's `id` and the revive rule un-merges it; `sync-repair.md`, "Metadata copies").
    @Test(arguments: CopyTokens.picked)
    func recordsSharingAnInstanceIDDoNotStopTheRun(tokens: CopyTokens) async throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        try store.seed(
            RepairSnapshot(
                documents: [document(1, correspondent: 10)],
                metadata: [correspondent(10, "Old", mergedInto: 11), correspondent(11, "New")],
                blobs: [blob(.text, 30, documentID: 1)]))
        // The copy: same `instanceID` and `id` as 11. The seeded row is the first-inserted one.
        let context = ModelContext(store.container)
        let original = try #require(
            try context.fetch(FetchDescriptor<Correspondent>()).first { $0.instanceID == uuid(11) })
        original.tiebreaker = tokens.tokens.first
        let copy = Correspondent(name: "New", createdAt: at(11))
        (copy.id, copy.instanceID, copy.tiebreaker) = (uuid(1011), uuid(11), tokens.tokens.second)
        context.insert(copy)
        try context.save()

        let report = try #require(
            await RepairRunner(modelContainer: store.container, clock: { repairTime }, sightings: nil).run(
                hasCompletedImport: true, dedupe: .never))
        #expect(report.failed.isEmpty)
        let after = try store.full()
        #expect(after.blob(30)?.linkedDocumentInstanceID == uuid(1), "the later passes ran")
        #expect(after.document(1)?.correspondent == uuid(11))
        #expect(after.record(10)?.isLive == false, "the tombstone stays merged")
        // The record the check was made on (the pick) is the one written.
        let stored = try #require(
            try ModelContext(store.container).fetch(FetchDescriptor<Document>()).first { $0.instanceID == uuid(1) })
        #expect(stored.correspondent?.tiebreaker == CopyTokens.smaller, "\(tokens)")
    }
}
