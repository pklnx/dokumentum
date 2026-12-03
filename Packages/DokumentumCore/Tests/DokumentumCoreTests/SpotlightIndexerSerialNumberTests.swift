import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The archive serial number in Spotlight (pklnx/dokumentum-legacy#14, part 3; plan §7, Q7, Revision 1 R1.7): a keyword "ASN 42", never in the
/// description or the text. A number edit reaches its item, and item format 3 re-indexes a format-2 index once.
/// Favorites are not in Spotlight.
struct SpotlightIndexerSerialNumberTests {
    @Test func theNumberIsAKeyword() async throws {
        let harness = try SpotlightHarness()
        let ids = try SpotlightStore.insert(
            [.init(title: "Strom", correspondent: "Stadtwerke"), .init(title: "Ohne Nummer")], in: harness.container)
        try SpotlightStore.edit(ids[0], in: harness.container) { document, _ in
            document.archiveSerialNumber = 42
            document.isFavorite = true
        }
        try SpotlightStore.edit(ids[1], in: harness.container) { document, _ in document.isFavorite = true }
        await harness.indexer().runPass()
        let items = await harness.items()

        let numbered = try #require(items[ids[0]])
        #expect(numbered.keywords == ["Stadtwerke", "ASN 42"])
        #expect(!numbered.contentDescription.contains("42"))
        #expect(!numbered.textContent.contains("ASN"))
        #expect(try #require(items[ids[1]]).keywords == [])
    }

    /// A number edit alone, without `modifiedAt` (so only the number can change the fingerprint), pushes that item
    /// once; a favorite toggle changes no item.
    @Test func aNumberEditChangesTheFingerprintAndPushesOnce() async throws {
        let harness = try SpotlightHarness()
        let ids = try SpotlightStore.insert((0..<3).map { .init(title: "Akte \($0)") }, in: harness.container)
        let indexer = harness.indexer()
        await indexer.runPass()
        let before = try #require(harness.state.state?.fingerprints[ids[1].uuidString])
        await harness.index.clearCalls()

        try SpotlightStore.edit(ids[1], in: harness.container) { document, _ in document.archiveSerialNumber = 7 }
        try SpotlightStore.edit(ids[2], in: harness.container) { document, _ in document.isFavorite = true }
        let report = await indexer.runPass()
        #expect(report.outcome == .done)
        #expect(report.full == nil)
        #expect(await harness.pushed() == [ids[1]])
        #expect(try #require(await harness.items()[ids[1]]).keywords == ["ASN 7"])
        #expect(try #require(harness.state.state?.fingerprints[ids[1].uuidString]) != before)
    }

    /// A state written by a format-2 build (before the number) re-indexes everything once with the current format.
    @Test func aFormat2StateReindexesEverything() async throws {
        let harness = try SpotlightHarness()
        let ids = try SpotlightStore.insert((0..<3).map { .init(title: "Akte \($0)") }, in: harness.container)
        await harness.indexer(SpotlightHarness.configuration(formatVersion: 2)).runPass()
        #expect(harness.state.state?.formatVersion == 2)
        await harness.index.clearCalls()

        let report = await harness.indexer().runPass()
        #expect(report.full == .formatVersion)
        #expect(await harness.index.count(of: .deleteAll) == 1)
        #expect(Set(await harness.pushed()) == Set(ids))
        #expect(harness.state.state?.formatVersion == SpotlightItem.formatVersion)
    }

    /// The format is 4 since the items follow the pick (pklnx/dokumentum-legacy#344): a state of format 3, written when the metadata followed the
    /// oldest copy and an empty slot of the pick stayed empty, re-indexes everything once. *Counter-proof:* `formatVersion`
    /// left at 3 fails the version pin and the full re-index.
    @Test func aFormat3StateReindexesEverything() async throws {
        #expect(SpotlightItem.formatVersion == 4)
        let harness = try SpotlightHarness()
        let ids = try SpotlightStore.insert((0..<3).map { .init(title: "Akte \($0)") }, in: harness.container)
        await harness.indexer(SpotlightHarness.configuration(formatVersion: 3)).runPass()
        #expect(harness.state.state?.formatVersion == 3)
        await harness.index.clearCalls()

        let report = await harness.indexer().runPass()
        #expect(report.full == .formatVersion)
        #expect(Set(await harness.pushed()) == Set(ids))
        #expect(harness.state.state?.formatVersion == 4)
    }
}
