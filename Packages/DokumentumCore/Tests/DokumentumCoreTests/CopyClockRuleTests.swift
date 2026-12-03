import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The clock rule of a write on a document with copies (pklnx/dokumentum-legacy#339, N4; test 13): the date it stores is the later of `now` and
/// the latest `modifiedAt` among **all** copies plus 1 ms, in whole milliseconds, so the written copy stays the pick on a
/// device whose clock is behind. One test per writer (the editor, move, restore and the repair `touch`); the Kit
/// function is in `CopyDatesTests`.
///
/// Fixture: the pick is **ahead of `now`** by more than its gap to the other copy, the other copy is ahead of `now` too,
/// and the other copy has the smaller token. *Counter-proof:* the raw `now` flips the pick for each writer; a rule that
/// adds more than 1 ms, or none, fails the exact value.
struct CopyClockRuleTests {
    /// The clock of the writer, behind both copies.
    static let now = processingStart.addingTimeInterval(hour)
    static let otherModified = now.addingTimeInterval(500)
    static let pickModified = now.addingTimeInterval(800)

    /// The copies: the other one inserted first with the smaller token and the earlier `modifiedAt`.
    static func specs() -> [CopySpec] {
        [
            CopySpec("Other", token: copyToken(1), modifiedAt: otherModified, createdAt: processingStart),
            CopySpec(
                "Pick", token: copyToken(2), modifiedAt: pickModified, createdAt: processingStart.addingTimeInterval(1)),
        ]
    }

    // MARK: The repair `touch`

    @Test func theRepairTouchKeepsThePickAheadOfTheOtherCopy() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies(Self.specs(), into: store.container)
        let context = ModelContext(store.container)
        let winner = Correspondent(name: "Stadtwerke")
        let loser = Correspondent(name: "Stadtwerke alt")
        context.insert(winner)
        context.insert(loser)
        (loser.mergedIntoID, loser.mergedAt) = (winner.id, processingStart)
        for document in try context.fetch(FetchDescriptor<Document>()) where document.title == "Pick" {
            document.correspondent = loser
        }
        try context.save()

        let report = try RepairRun.perform(
            in: store.container, now: Self.now, hasCompletedImport: true, dedupe: .never, sightings: nil)

        #expect(report.skipped.isEmpty && report.saves == 1, "\(report.passes)")
        let rows = try TestSupport.rows(of: id, in: store.container)
        #expect(rows["Pick"]?.correspondent == winner.instanceID, "the repair wrote the pick")
        #expect(
            rows["Pick"]?.modifiedAt == CopyDates.date(milliseconds: SavedViewOrder.milliseconds(Self.pickModified) + 1)
        )
        #expect(rows["Other"]?.modifiedAt == Self.otherModified, "the other copy is not touched")
        let kept = try ProcessingQueue.fetch(id, in: ModelContext(store.container))
        #expect(kept?.title == "Pick", "the repaired copy is still the pick")
    }

    /// A document without copies gets exactly the whole millisecond of `now`, even when its own `modifiedAt` is ahead.
    @Test func aDocumentWithoutCopiesGetsTheWholeMillisecondOfNow() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies(
            [CopySpec("Alone", token: copyToken(1), modifiedAt: Self.pickModified)], into: store.container)
        let context = ModelContext(store.container)
        let winner = Correspondent(name: "Stadtwerke")
        let loser = Correspondent(name: "Stadtwerke alt")
        context.insert(winner)
        context.insert(loser)
        (loser.mergedIntoID, loser.mergedAt) = (winner.id, processingStart)
        for document in try context.fetch(FetchDescriptor<Document>()) { document.correspondent = loser }
        try context.save()

        let report = try RepairRun.perform(
            in: store.container, now: Self.now, hasCompletedImport: true, dedupe: .never, sightings: nil)

        #expect(report.saves == 1, "\(report.passes)")
        #expect(
            try TestSupport.rows(of: id, in: store.container)["Alone"]?.modifiedAt
                == CopyDates.wholeMilliseconds(Self.now))
    }
}
