import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// "Apply Matching Rules" (plan of pklnx/dokumentum-legacy#10, §6, T6; P3): which documents it looks at, what it writes, idempotence, the
/// batch's fallback to single writes, cancellation between batches and its report.
struct MatchingRunTests {
    static let text = "Stadtwerke Musterstadt: Ihre Jahresabrechnung Strom"

    /// Review N7: every document outside the trash with non-empty text, in any state but `unknown`.
    @Test func itAppliesToEveryStateWithTextAndSkipsUnknownTrashedAndTextless() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertRule(.tag, "Strom", .any, "Strom")
        var applies: [UUID] = []
        for state in ["done", "classify", "pending", "processing", "failed"] {
            applies.append(try store.insertWithText(Self.text, stateRaw: state))
        }
        let unknown = try store.insertWithText(Self.text, stateRaw: "archived-by-a-newer-build")
        let trashed = try store.insertWithText(Self.text, trashed: true)
        let empty = try store.insertWithText("")
        let noText = try store.insert(stateRaw: "done", text: false)

        let report = try #require(await store.matchingRun().run())

        #expect(report.documents == 5)
        #expect(report.changed == 5)
        #expect(report.saves == 1, "one batch")
        for id in applies { #expect(try store.matched(id).tags == ["Strom"]) }
        for id in [unknown, trashed, empty, noText] { #expect(try store.matched(id).tags.isEmpty) }
        #expect(try store.row(applies[2]).stateRaw == "pending", "the run never writes the state")
    }

    /// T4: an empty correspondent and type are filled, set ones kept, tags added, nothing touched.
    @Test func itFillsOnlyEmptyFieldsAndAddsTags() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertRule(.correspondent, "Stadtwerke", .any, "Stadtwerke")
        try store.insertRule(.documentType, "Abrechnung", .any, "Jahresabrechnung")
        try store.insertRule(.tag, "Strom", .any, "Strom")
        let bank = try store.insertMetadata(.correspondent, "Meine Bank")
        let mine = try store.insertMetadata(.tag, "Mein Tag")
        let empty = try store.insertWithText(Self.text)
        let set = try store.insertWithText(Self.text)
        try store.link(set, .correspondent, bank)
        try store.link(set, .tag, mine)

        let report = try #require(await store.matchingRun().run())

        #expect(report.changed == 2)
        #expect(
            try store.matched(empty)
                == MatchedRow(
                    correspondent: "Stadtwerke", documentType: "Abrechnung", tags: ["Strom"],
                    modifiedAt: processingStart))
        #expect(
            try store.matched(set)
                == MatchedRow(
                    correspondent: "Meine Bank", documentType: "Abrechnung", tags: ["Mein Tag", "Strom"],
                    modifiedAt: processingStart))
    }

    /// A second run changes nothing and saves nothing (counter-proof: save even without a change).
    @Test func aSecondRunChangesAndSavesNothing() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertRule(.correspondent, "Stadtwerke", .any, "Stadtwerke")
        try store.insertRule(.tag, "Strom", .any, "Strom")
        for _ in 0..<3 { try store.insertWithText(Self.text) }
        let first = try #require(await store.matchingRun(batchSize: 2).run())
        #expect(first.changed == 3)
        #expect(first.saves == 2)

        let saves = SaveCounter(store.container)
        let second = try #require(await store.matchingRun(batchSize: 2).run())

        #expect(second.documents == 3)
        #expect(second.changed == 0)
        #expect(second.saves == 0)
        #expect(saves.count == 0)
    }

    /// An edit saved in a batch's window makes the batch roll back; its documents are written one by one, the edit
    /// stays and the others are saved (counter-proof: drop the fallback). A document whose own write meets another
    /// save again is skipped and counted.
    @Test(arguments: [false, true])
    func aBatchThatMeetsAnEditFallsBackToSingleWrites(editAgain: Bool) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertRule(.correspondent, "Stadtwerke", .any, "Stadtwerke")
        try store.insertRule(.tag, "Strom", .any, "Strom")
        let bank = try store.insertMetadata(.correspondent, "Meine Bank")
        let ids = try (0..<3).map { _ in try store.insertWithText(Self.text) }
        let edited = ids[1]
        let edits = Mutex(0)
        let hooks = MatchingRun.Hooks(beforeCheck: { write in
            let count = edits.withLock { count in
                count += 1
                return count
            }
            switch write {
            case .batch where count == 1:
                try store.link(edited, .correspondent, bank)
            case .single where editAgain:
                try store.edit(edited) { document, _ in document.title = "Edited \(count)" }
            default:
                break
            }
        })

        let report = try #require(await store.matchingRun(hooks: hooks).run())

        #expect(try store.matched(edited).correspondent == "Meine Bank", "the edit stays")
        for id in ids where id != edited {
            #expect(
                try store.matched(id)
                    == MatchedRow(
                        correspondent: "Stadtwerke", documentType: nil, tags: ["Strom"], modifiedAt: processingStart))
        }
        if editAgain {
            #expect(report.changed == 2)
            #expect(report.skipped == 1)
            #expect(try store.matched(edited).tags.isEmpty, "skipped: nothing written")
        } else {
            #expect(report.changed == 3)
            #expect(report.skipped == 0)
            #expect(try store.matched(edited).tags == ["Strom"])
        }
        #expect(report.saves == report.changed, "single writes after the rollback")
    }

    /// A cancel between batches leaves the earlier batches saved and the later ones untouched.
    @Test func aCancelBetweenBatchesKeepsTheEarlierBatches() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertRule(.tag, "Strom", .any, "Strom")
        let ids = try (0..<3).map { _ in try store.insertWithText(Self.text) }.sorted { $0.uuidString < $1.uuidString }
        let firstBatch = Checkpoint()
        defer { firstBatch.release() }
        let hooks = MatchingRun.Hooks(afterBatch: { done in
            if done == 1 { await firstBatch.pass() }
        })
        let matching = store.matchingRun(batchSize: 1, hooks: hooks)

        let run = Task { await matching.run() }
        await firstBatch.reached()
        run.cancel()
        firstBatch.release()
        let report = try #require(await run.value)

        #expect(report.cancelled)
        #expect(report.changed == 1)
        #expect(try store.matched(ids[0]).tags == ["Strom"])
        #expect(try store.matched(ids[1]).tags.isEmpty)
        #expect(try store.matched(ids[2]).tags.isEmpty)
    }

    /// One run at a time per instance: a second call while one runs returns `nil`.
    @Test func aSecondRunWhileOneRunsIsRefused() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertRule(.tag, "Strom", .any, "Strom")
        try store.insertWithText(Self.text)
        let batch = Checkpoint()
        defer { batch.release() }
        // Only the first batch stops: a second run that is not refused then finishes and fails the test, never hangs.
        let stopped = Mutex(false)
        let matching = store.matchingRun(
            hooks: MatchingRun.Hooks(afterBatch: { _ in
                let first = stopped.withLock { stopped in
                    defer { stopped = true }
                    return !stopped
                }
                if first { await batch.pass() }
            }))

        let run = Task { await matching.run() }
        await batch.reached()
        let second = await matching.run()
        batch.release()
        let first = await run.value

        #expect(second == nil)
        #expect(first?.changed == 1)
    }

    /// Invalid and slow rules are reported by name and skipped; a document left without a correspondent because
    /// two matched is counted. The callback budget keeps the slow case bounded without a clock.
    @Test func invalidSlowAndAmbiguousCasesAreReported() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertRule(.tag, "Kaputt", .regex, "(abc")
        try store.insertRule(.tag, "Langsam", .regex, "(a+)+$")
        try store.insertRule(.tag, "Strom", .any, "Strom")
        try store.insertRule(.correspondent, "Stadtwerke", .any, "Stadtwerke")
        try store.insertRule(.correspondent, "Musterstadt", .any, "Musterstadt")
        let slowText = Self.text + " " + String(repeating: "a", count: 26) + "!"
        let ids = try (0..<2).map { _ in try store.insertWithText(slowText) }

        let report = try #require(await store.matchingRun(budget: .progressCallbacks(1_000)).run())

        #expect(report.invalidRules == ["Kaputt"])
        #expect(report.slowRules == ["Langsam"])
        #expect(report.ambiguous == 2)
        #expect(report.changed == 2)
        for id in ids {
            #expect(try store.matched(id).tags == ["Strom"])
            #expect(try store.matched(id).correspondent == nil)
        }
    }

    // MARK: Fix round 1 of pklnx/dokumentum-legacy#205

    /// Review A, B2: a rename and a rule edit of the correspondent and tag the batch links, saved in the batch's
    /// window, survive: the batch backs off and its documents are written one by one (counter-proof: leave the linked
    /// metadata rows out of the batch's and the single write's checks).
    @Test func anEditOfALinkedRecordInTheBatchsWindowSurvives() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let correspondent = try store.insertRule(.correspondent, "Stadtwerke", .any, "Stadtwerke")
        let tag = try store.insertRule(.tag, "Strom", .any, "Strom")
        let ids = try (0..<2).map { _ in try store.insertWithText(Self.text) }
        let hooks = MatchingRun.Hooks(
            beforeCheck: once({ $0 == MatchingRun.Write.batch }) {
                try store.renameMetadata(.correspondent, correspondent, to: "Stadtwerke GmbH")
                try store.setRule(.correspondent, correspondent, .any, "Stadtwerke GmbH")
                try store.renameMetadata(.tag, tag, to: "Strom neu")
            })

        let report = try #require(await store.matchingRun(hooks: hooks).run())

        #expect(report.changed == 2)
        #expect(report.saves == 2, "one by one after the batch met the edits")
        #expect(try store.metadataName(.correspondent, correspondent) == "Stadtwerke GmbH")
        #expect(try store.rawRule(.correspondent, correspondent)?.pattern == "Stadtwerke GmbH")
        #expect(try store.metadataName(.tag, tag) == "Strom neu")
        for id in ids { #expect(try store.matched(id).tags == ["Strom neu"]) }
    }

    /// The same edits in a single write's window (after the batch met a document edit): that write backs off, its
    /// document is skipped, the edits survive and the other document is written (counter-proof as above).
    @Test func anEditOfALinkedRecordInASingleWritesWindowSurvives() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let correspondent = try store.insertRule(.correspondent, "Stadtwerke", .any, "Stadtwerke")
        let tag = try store.insertRule(.tag, "Strom", .any, "Strom")
        let ids = try (0..<2).map { _ in try store.insertWithText(Self.text) }
        let edited = Mutex(false)
        let hooks = MatchingRun.Hooks(beforeCheck: { write in
            switch write {
            case .batch:
                try store.edit(ids[0]) { document, _ in document.title = "Edited" }
            case .single:
                let first = edited.withLock { edited in
                    defer { edited = true }
                    return !edited
                }
                guard first else { return }
                try store.renameMetadata(.correspondent, correspondent, to: "Stadtwerke GmbH")
                try store.setRule(.correspondent, correspondent, .any, "Stadtwerke GmbH")
                try store.renameMetadata(.tag, tag, to: "Strom neu")
            }
        })

        let report = try #require(await store.matchingRun(hooks: hooks).run())

        #expect(report.changed == 1)
        #expect(report.skipped == 1)
        #expect(try store.metadataName(.correspondent, correspondent) == "Stadtwerke GmbH")
        #expect(try store.rawRule(.correspondent, correspondent)?.pattern == "Stadtwerke GmbH")
        #expect(try store.metadataName(.tag, tag) == "Strom neu")
        #expect(try ids.map { try store.matched($0).tags }.sorted { $0.count < $1.count } == [[], ["Strom neu"]])
    }

    /// Review A, B1 (P5): copies of a rule record sharing an `instanceID` never make the run skip a document on every
    /// run. Since pklnx/dokumentum-legacy#331 the pick's rule applies: a live pick links on the first run, a tombstone pick (the merge's loser
    /// next to its live copy) is no rule, and only tied copies are counted as a rule that never applies
    /// (counter-proofs: the old `withoutCopies`, every copied record no rule, fails the live-pick cases; filtering by
    /// `isLive` before the pick applies the hidden live copy's rule when the tombstone is the pick).
    @Test(arguments: [false, true], CopyTokens.allCases)
    func aCopiedRuleRecordDoesNotMakeTheRunSkipForEver(tombstoneFirst: Bool, tokens: CopyTokens) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertCopiedCorrespondent(tombstoneFirst: tombstoneFirst, tokens: tokens)
        let id = try store.insertWithText(Self.text)

        let first = try #require(await store.matchingRun().run())
        let second = try #require(await store.matchingRun().run())

        // The original is the first-inserted row; with `tombstoneFirst` it is the tombstone.
        let applies = tokens != .tied && !(tombstoneFirst && tokens == .pickFirst)
        #expect(first.skipped == 0)
        #expect(second.skipped == 0)
        #expect(
            first.copiedRules == (tokens == .tied ? 1 : 0),
            "only tied copies are counted (review A of pklnx/dokumentum-legacy#205, N6)")
        #expect(first.changed == (applies ? 1 : 0), "\(first)")
        #expect(second.changed == 0)
        #expect(try store.matched(id).correspondent == (applies ? "Stadtwerke" : nil))
    }

    /// Review B, N3: a merged-away correspondent's rule does not count, also not for P2: next to a live record that
    /// matches too, the live one is set (counter-proof: no tombstone filter in `MatchingStore.readRules`).
    @Test func aTombstonesRuleDoesNotMakeALiveMatchAmbiguous() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let keeper = try store.insertRule(.correspondent, "Stadtwerke Musterstadt", .any, "Musterstadt")
        try store.insertRule(.correspondent, "Stadtwerke alt", .any, "Stadtwerke", mergedInto: keeper)
        let id = try store.insertWithText(Self.text)

        let report = try #require(await store.matchingRun().run())

        #expect(report.ambiguous == 0)
        #expect(try store.matched(id).correspondent == "Stadtwerke Musterstadt")
    }

    // MARK: Fix round 2 of pklnx/dokumentum-legacy#205

    /// Review A, B3 (probe C): a correspondent rule that times out leaves only that document's correspondent empty;
    /// the later documents of the run still get "Stadtwerke" (counter-proof: skip it for the rest of the run, as tag
    /// rules are). The callback budget keeps the slow case bounded without a clock; the ordinary documents call back
    /// fewer than 1,000 times.
    @Test func aSlowCorrespondentRuleLeavesOnlyItsOwnDocumentEmpty() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertRule(.correspondent, "Stadtwerke", .any, "Stadtwerke")
        try store.insertRule(.correspondent, "Langsam", .regex, "(a+)+$")
        let slow = try store.insertWithText("Stadtwerke " + String(repeating: "a", count: 26) + "!")
        let first = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        try store.edit(slow) { document, _ in document.instanceID = first }
        var later: [UUID] = []
        for index in 0..<3 {
            let id = try store.insertWithText(Self.text)
            let fixed = try #require(UUID(uuidString: "FFFFFFFF-0000-0000-0000-00000000000\(index)"))
            try store.edit(id) { document, _ in document.instanceID = fixed }
            later.append(fixed)
        }

        let report = try #require(await store.matchingRun(budget: .progressCallbacks(1_000), batchSize: 1).run())

        #expect(report.slowRules == ["Langsam"])
        #expect(report.ambiguous == 1, "only the document where it timed out")
        #expect(try store.matched(first).correspondent == nil)
        for id in later { #expect(try store.matched(id).correspondent == "Stadtwerke") }
    }
}
