import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Notes in Spotlight (pklnx/dokumentum-legacy#14, part 2; plan §7, Q7): searchable through `textContent`, before the text and inside its cap,
/// never shown. A note edit reaches its item, and item format 2 re-indexes a format-1 index once.
struct SpotlightIndexerNotesTests {
    static let note = "**Schadenfreiheitsklasse** SF 12, [Portal](https://example.com/vertrag)"

    /// The note leads `textContent`, then a blank line and the text; the description and keywords never hold it.
    @Test func theNoteIsInTheTextContentBeforeTheText() async throws {
        let harness = try SpotlightHarness()
        let ids = try SpotlightStore.insert(
            [
                .init(title: "Kfz", text: "Versicherungsschein 2026", correspondent: "Versicherung"),
                .init(title: "Nur Notiz"),
                .init(title: "Nur Text", text: "Zählerstand"),
            ], in: harness.container)
        try SpotlightStore.edit(ids[0], in: harness.container) { document, _ in document.notes = Self.note }
        try SpotlightStore.edit(ids[1], in: harness.container) { document, _ in document.notes = "Rückruf" }
        await harness.indexer().runPass()
        let items = await harness.items()

        let both = try #require(items[ids[0]])
        #expect(both.textContent == Self.note + "\n\n" + "Versicherungsschein 2026")
        #expect(!both.contentDescription.contains("Schadenfreiheitsklasse"))
        #expect(!both.keywords.contains { $0.contains("Schadenfreiheitsklasse") })
        #expect(try #require(items[ids[1]]).textContent == "Rückruf")
        #expect(try #require(items[ids[2]]).textContent == "Zählerstand")
    }

    /// A long text is cut after the note, so the note is always whole and the whole stays inside the cap.
    @Test func aLongTextIsCutAfterTheNote() async throws {
        let harness = try SpotlightHarness()
        let line = String(repeating: "Wort ", count: 19) + "Ende\n"
        let id = try SpotlightStore.insert(
            .init(title: "Lang", text: String(repeating: line, count: 3_000)), in: harness.container)
        try SpotlightStore.edit(id, in: harness.container) { document, _ in document.notes = Self.note }
        await harness.indexer().runPass()
        let text = try #require(await harness.items()[id]).textContent
        #expect(text.hasPrefix(Self.note + "\n\nWort"))
        #expect(text.utf8.count <= SpotlightLimits.textBytes)
        #expect(text.utf8.count > SpotlightLimits.textBytes - 100)
    }

    /// A note edit alone, without `modifiedAt` (so only the note can change the fingerprint), pushes that item once.
    @Test func aNoteEditChangesTheFingerprintAndPushesOnce() async throws {
        let harness = try SpotlightHarness()
        let ids = try SpotlightStore.insert((0..<3).map { .init(title: "Akte \($0)") }, in: harness.container)
        let indexer = harness.indexer()
        await indexer.runPass()
        let before = try #require(harness.state.state?.fingerprints[ids[1].uuidString])
        await harness.index.clearCalls()

        try SpotlightStore.edit(ids[1], in: harness.container) { document, _ in document.notes = "Garantie bis März" }
        let report = await indexer.runPass()
        #expect(report.outcome == .done)
        #expect(report.full == nil)
        #expect(await harness.pushed() == [ids[1]])
        #expect(try #require(await harness.items()[ids[1]]).textContent == "Garantie bis März")
        #expect(try #require(harness.state.state?.fingerprints[ids[1].uuidString]) != before)
    }

    /// A state written by a format-1 build (before notes) re-indexes everything once with this build's format.
    @Test func aFormat1StateReindexesEverything() async throws {
        let harness = try SpotlightHarness()
        let ids = try SpotlightStore.insert((0..<3).map { .init(title: "Akte \($0)") }, in: harness.container)
        await harness.indexer(SpotlightHarness.configuration(formatVersion: 1)).runPass()
        #expect(harness.state.state?.formatVersion == 1)
        try SpotlightStore.edit(ids[0], in: harness.container) { document, _ in document.notes = "Notiz" }
        await harness.index.clearCalls()

        let report = await harness.indexer().runPass()
        #expect(report.full == .formatVersion)
        #expect(await harness.index.count(of: .deleteAll) == 1)
        #expect(Set(await harness.pushed()) == Set(ids))
        #expect(harness.state.state?.formatVersion == SpotlightItem.formatVersion)
        #expect(try #require(await harness.items()[ids[0]]).textContent == "Notiz")
    }
}
