import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// The readers that must follow a purge (pklnx/dokumentum-legacy#16, part 1b; plan §5, D4): Spotlight, search and matching. A purge is a
/// delete like Empty Trash's, so each already handles it; these pin that neither a purge nor what it leaves brings a
/// document back or fails.
@MainActor
struct TrashPurgeSpotlightTests {
    /// After a purge, the purged document has no item and no fingerprint, and the next pass has nothing to do.
    /// Counter-proof: keep the fingerprints of deleted rows, and the fingerprint stays.
    @Test func aPurgedDocumentHasNoItemAndNoFingerprint() async throws {
        let harness = try SpotlightHarness()
        let ids = try SpotlightStore.insert(count: 2, in: harness.container)
        let indexer = harness.indexer()
        await indexer.runPass()
        #expect(harness.fingerprinted() == Set(ids))

        try purgeAsDue([ids[0]], in: harness.container, now: Date())
        await indexer.runPass()
        #expect(await harness.deleted() == [ids[0]])
        #expect(Set(await harness.items().keys) == [ids[1]])
        #expect(harness.fingerprinted() == [ids[1]])

        await harness.index.clearCalls()
        let report = await indexer.runPass()
        #expect(report.outcome == .done)
        #expect(await harness.index.calls.allSatisfy { $0 == .lastClientState }, "nothing left to do")
    }
}

@MainActor
struct TrashPurgeSearchTests {
    /// A trashed document is indexed (the Trash's scope finds it); its purge removes it through the history delete.
    /// Counter-proof: skip history deletes, and it is still found.
    @Test func aPurgedDocumentLeavesTheIndex() async throws {
        let container = try TestSupport.makeContainerOnDisk()
        let document = try SearchStore.insert(title: "Altbau", text: "Mietvertrag", tags: ["Wohnung"], in: container)
        let other = try SearchStore.insert(title: "Neubau", text: "Kaufvertrag", tags: [], in: container)
        // Trashed before the build, as `purgeAsDue` would trash it, so the purge is the one save the index sees.
        try SearchStore.edit(document, in: container) { $0.deletedAt = purgeDue.addingTimeInterval(-40 * purgeDay) }
        let indexer = SearchIndexer(container: container)
        let recorder = StateRecorder(indexer.updates())
        defer {
            recorder.cancel()
            indexer.stop()
        }
        indexer.start()
        await recorder.ready.wait()
        #expect(await indexer.search("mietvertrag").matches == [document])

        try purgeAsDue([document], in: container, now: purgeDue)
        await recorder.ready.wait(for: 2)
        #expect(await indexer.search("mietvertrag").matches == [])
        #expect(await indexer.search("altbau").matches == [])
        #expect(await indexer.search("kaufvertrag").matches == [other])
        #expect(await indexer.statistics.documents == 1)
    }
}

struct TrashPurgeMatchingTests {
    static let text = "Stadtwerke Musterstadt: Ihre Jahresabrechnung Strom"

    /// A purge (here or imported from the other device) between a matching run's read and its write: the run's
    /// batch meets the change, falls back to single writes, leaves the purged document alone, writes the others and
    /// reports no failure. Counter-proof: the single write force-unwraps the fetched row, and the run crashes.
    @Test func aPurgeBetweenTheReadAndTheWriteIsNoError() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertRule(.correspondent, "Stadtwerke", .any, "Stadtwerke")
        let ids = try (0..<3).map { _ in try store.insertWithText(Self.text) }
        let purged = ids[1]
        let container = store.container
        let hooks = MatchingRun.Hooks(
            beforeCheck: once({ $0 == .batch }) {
                try purgeAsDue([purged], in: container, now: processingStart)
            })

        let report = try #require(await store.matchingRun(hooks: hooks).run())
        #expect(!report.failed)
        #expect(report.changed == 2, "\(report)")
        #expect(report.skipped == 0)
        let remaining = try ModelContext(container).fetch(FetchDescriptor<Document>()).map(\.instanceID)
        #expect(Set(remaining) == [ids[0], ids[2]])
        for id in [ids[0], ids[2]] {
            #expect(try store.matched(id).correspondent == "Stadtwerke")
        }
    }
}
