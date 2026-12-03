import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Two `Document` rows sharing an `instanceID` (a copied record): every reader and writer meets the pick
/// (`DocumentCopies`, `CopyOrder.pick`), so the repair plans, applies and checks on one row, and the processing queue
/// writes that row too (review A of pklnx/dokumentum-legacy#96, N2; review B, B-D1, from its probe; rewritten for the pick in pklnx/dokumentum-legacy#339). Each
/// copy has an explicit token and `modifiedAt`: the pick is the **last modified** copy, it has the **later
/// `createdAt`** and the **larger token** and it is the one **inserted second**. A reader that picks the oldest
/// `createdAt`, the smaller token or the store's first row picks the other copy for certain.
struct SharedInstanceIDTests {
    /// The copy the readers pick, by title: modified last, with the later `createdAt` and the larger token.
    private static let picked = "Newer copy"
    private static let hidden = "Older"

    private static func older() -> CopySpec {
        CopySpec(
            hidden, token: copyToken(1), modifiedAt: processingStart.addingTimeInterval(100), createdAt: processingStart
        )
    }

    private static func newer() -> CopySpec {
        CopySpec(
            picked, token: copyToken(2), modifiedAt: processingStart.addingTimeInterval(200),
            createdAt: processingStart.addingTimeInterval(60))
    }

    /// The copy each reader keeps, by title.
    private func kept(_ id: UUID, in store: ProcessingStore) throws -> (plan: String?, check: String?, queue: String?) {
        let plan = try RepairStore.read(in: ModelContext(store.container)).records.documents[id]?.title
        let check = try RowRecords.read([RowKey(entity: .document, instanceID: id)], in: ModelContext(store.container))
            .documents[id]?.title
        let queue = try ProcessingQueue.fetch(id, in: ModelContext(store.container))?.title
        return (plan, check, queue)
    }

    /// Two copies, the older inserted first (so the pick is the second row the store returns); `point` gives each its
    /// correspondent: a live "Stadtwerke" and a tombstone "Stadtwerke alt" merged into it.
    private func seed(_ store: ProcessingStore, specs: [CopySpec]? = nil, point: (_ picked: Bool) -> Bool) throws
        -> UUID
    {
        let id = try TestSupport.insertCopies(specs ?? [Self.older(), Self.newer()], into: store.container)
        let context = ModelContext(store.container)
        let winner = Correspondent(name: "Stadtwerke")
        let loser = Correspondent(name: "Stadtwerke alt")
        context.insert(winner)
        context.insert(loser)
        (loser.mergedIntoID, loser.mergedAt) = (winner.id, processingStart)
        for document in try context.fetch(FetchDescriptor<Document>()) {
            if point(document.title == Self.picked) { document.correspondent = loser }
        }
        try context.save()
        return id
    }

    private func correspondent(of title: String, _ id: UUID, in store: ProcessingStore) throws -> String? {
        try ModelContext(store.container).fetch(
            FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == id })
        )
        .first { $0.title == title }?.correspondent?.name
    }

    /// The pick points to the tombstone: the repair plans the repoint on it and applies it to it. With the plan on
    /// another copy than the apply, the repoint is never planned or always skipped. The repair touches the pick
    /// only, by the clock rule: its `modifiedAt` becomes the whole millisecond of `now` and it stays the pick (test
    /// 13's repair case, read from the store).
    @Test func theRepairRepointsTheCopyItPlannedOn() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try seed(store) { picked in picked }

        let before = try kept(id, in: store)
        #expect(before.plan == Self.picked && before.check == Self.picked && before.queue == Self.picked, "\(before)")
        let now = processingStart.addingTimeInterval(hour)
        let report = try RepairRun.perform(
            in: store.container, now: now, hasCompletedImport: true, dedupe: .never, sightings: nil)

        #expect(report.skipped.isEmpty, "\(report.passes)")
        #expect(report.plan.operations.count == 1, "\(report.plan)")
        #expect(try correspondent(of: Self.picked, id, in: store) == "Stadtwerke")
        #expect(try correspondent(of: Self.hidden, id, in: store) == nil)
        let rows = try TestSupport.rows(of: id, in: store.container)
        #expect(rows[Self.picked]?.modifiedAt == CopyDates.wholeMilliseconds(now))
        #expect(
            rows[Self.hidden]?.modifiedAt == processingStart.addingTimeInterval(100), "the other copy is not touched")
        #expect(try kept(id, in: store).queue == Self.picked, "the repaired copy is still the pick")
    }

    /// Review B's probe: only the copy that is not the pick points to the tombstone. The repair plans nothing for it
    /// (pklnx/dokumentum-legacy#56: only the first copy of an `instanceID` takes part) and, above all, skips nothing on every run.
    @Test func aReferenceOnTheCopyThatIsNotKeptIsNeitherPlannedNorSkipped() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try seed(store) { picked in !picked }

        let before = try kept(id, in: store)
        #expect(before.plan == before.check, "the plan reads \(before.plan ?? "-"), the check \(before.check ?? "-")")
        let report = try RepairRun.perform(
            in: store.container, now: processingStart.addingTimeInterval(hour), hasCompletedImport: true,
            dedupe: .never, sightings: nil)

        #expect(report.skipped.isEmpty, "\(report.passes)")
        #expect(report.saves == 0)
    }

    /// Equal `modifiedAt`: the smaller token decides everywhere. **The smaller token is on the second-inserted copy**,
    /// so a reader that keeps the store's first row fails (N9, fixture ii).
    @Test func equalDatesLetTheSmallerTokenDecideEverywhere() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let specs = [
            CopySpec("Newer copy", token: copyToken(2)), CopySpec("Older", token: copyToken(1)),
        ]
        let id = try seed(store, specs: specs) { picked in !picked }

        let kept = try kept(id, in: store)
        #expect(kept.plan == "Older" && kept.check == "Older" && kept.queue == "Older", "\(kept)")
        let report = try RepairRun.perform(
            in: store.container, now: processingStart.addingTimeInterval(hour), hasCompletedImport: true,
            dedupe: .never, sightings: nil)
        #expect(report.skipped.isEmpty, "\(report.passes)")
    }

    /// Equal `modifiedAt` and no tokens (rows a V4 build wrote): the last resort is the store's first row.
    @Test func equalDatesWithoutTokensKeepTheStoresFirstRowEverywhere() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let specs = [CopySpec("Newer copy"), CopySpec("Older")]
        let id = try seed(store, specs: specs) { picked in !picked }

        let kept = try kept(id, in: store)
        #expect(kept.plan == "Newer copy" && kept.check == "Newer copy" && kept.queue == "Newer copy", "\(kept)")
        let report = try RepairRun.perform(
            in: store.container, now: processingStart.addingTimeInterval(hour), hasCompletedImport: true,
            dedupe: .never, sightings: nil)
        #expect(report.skipped.isEmpty, "\(report.passes)")
    }

    /// The queue decides on the copy it writes: the other copy holds another device's fresh claim, the pick this
    /// device's own. The scan must decide on the pick, which is then processed, and the other copy is never touched.
    @Test func theQueueDecidesOnTheCopyItWrites() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let specs = [
            Self.older().with {
                $0.stateRaw = "processing"
                $0.device = deviceB
                $0.claimedAt = processingStart
            },
            Self.newer().with {
                $0.device = deviceA
                $0.claimedAt = processingStart
            },
        ]
        let id = try TestSupport.insertCopies(specs, into: store.container)

        let report = await store.queue(deviceA, clock: clock).run()

        #expect(report.done == 1, "\(report)")
        #expect(report.waiting == 0, "the scan decided on the other copy")
        let rows = try TestSupport.rows(of: id, in: store.container)
        #expect(rows[Self.picked]?.stateRaw == "done")
        #expect(rows[Self.hidden]?.deviceID == deviceB && rows[Self.hidden]?.stateRaw == "processing")
    }

    // MARK: The merge pass (review A of pklnx/dokumentum-legacy#96, D2-1; review B, B-D3)

    enum Insertion: String, CaseIterable { case pickFirst, pickSecond }
    enum LoserReference: String, CaseIterable { case both, onlyPick, onlyOther }

    /// Review B's six configurations: two live correspondents "Stadtwerke" (a same-name merge; the later one is the
    /// loser) and two copies of one document sharing an `instanceID`, inserted in either order, with the loser
    /// referenced by both copies or one. The merge lands on the first run and nothing is skipped; the pick is moved
    /// when it referenced the loser; the other copy keeps its reference, as it takes no part.
    @Test(arguments: Insertion.allCases, LoserReference.allCases)
    func aMergeLandsWhicheverCopyReferencesTheLoser(insertion: Insertion, reference: LoserReference) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies(
            insertion == .pickFirst ? [Self.newer(), Self.older()] : [Self.older(), Self.newer()],
            into: store.container)
        let context = ModelContext(store.container)
        let keeper = Correspondent(name: "Stadtwerke", createdAt: processingStart)
        let loser = Correspondent(name: "Stadtwerke", createdAt: processingStart.addingTimeInterval(10))
        context.insert(keeper)
        context.insert(loser)
        for document in try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == id })) {
            let isPick = document.title == Self.picked
            switch reference {
            case .both: document.correspondent = loser
            case .onlyPick: if isPick { document.correspondent = loser }
            case .onlyOther: if !isPick { document.correspondent = loser }
            }
        }
        try context.save()
        let (keeperID, loserID) = (keeper.instanceID, loser.instanceID)

        let report = try RepairRun.perform(
            in: store.container, now: processingStart.addingTimeInterval(hour), hasCompletedImport: true,
            dedupe: .never, sightings: nil)

        #expect(!report.passes.contains { $0.metAnotherSave }, "\(report.passes)")
        #expect(report.skipped.isEmpty, "\(report.passes)")
        let stored = try ModelContext(store.container).fetch(
            FetchDescriptor<Correspondent>(predicate: #Predicate { $0.instanceID == loserID }))
        #expect(stored.first?.mergedIntoID != nil, "the loser was not merged")
        let pickPointsTo = try correspondentID(of: Self.picked, id, in: store)
        let otherPointsTo = try correspondentID(of: Self.hidden, id, in: store)
        switch reference {
        case .both, .onlyPick: #expect(pickPointsTo == keeperID, "the pick was not moved")
        case .onlyOther: #expect(pickPointsTo == nil)
        }
        switch reference {
        case .both, .onlyOther: #expect(otherPointsTo == loserID, "the copy that is not the pick was written")
        case .onlyPick: #expect(otherPointsTo == nil)
        }
        let next = try RepairRun.perform(
            in: store.container, now: processingStart.addingTimeInterval(2 * hour), hasCompletedImport: true,
            dedupe: .never, sightings: nil)
        #expect(!next.passes.contains { $0.metAnotherSave }, "\(next.passes)")
        #expect(next.saves == 0, "the next run had something left to write")
    }

    /// Review A's probe: only the copy that is not the pick points at one of two same-name correspondents (the older
    /// one, or the loser). Two runs: the merge lands in the first, and the second meets no other save.
    @Test(arguments: [false, true])
    func aMergeLandsWhenOnlyTheOtherCopyPointsAtACorrespondent(atTheLoser: Bool) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies([Self.older(), Self.newer()], into: store.container)
        let context = ModelContext(store.container)
        let first = Correspondent(name: "Stadtwerke", createdAt: processingStart)
        let second = Correspondent(name: "Stadtwerke", createdAt: processingStart.addingTimeInterval(10))
        context.insert(first)
        context.insert(second)
        for document in try context.fetch(FetchDescriptor<Document>()) where document.title == Self.hidden {
            document.correspondent = atTheLoser ? second : first
        }
        try context.save()

        let now = processingStart.addingTimeInterval(hour)
        let firstRun = try RepairRun.perform(
            in: store.container, now: now, hasCompletedImport: true, dedupe: .never, sightings: nil)
        let secondRun = try RepairRun.perform(
            in: store.container, now: now, hasCompletedImport: true, dedupe: .never, sightings: nil)

        #expect(!firstRun.passes.contains { $0.metAnotherSave }, "\(firstRun.passes)")
        #expect(firstRun.saves == 1)
        #expect(!secondRun.passes.contains { $0.metAnotherSave }, "\(secondRun.passes)")
        #expect(secondRun.saves == 0)
        let merged = try ModelContext(store.container).fetch(FetchDescriptor<Correspondent>())
            .filter { $0.mergedIntoID != nil }
        #expect(merged.count == 1, "the two same-name correspondents were not merged")
        _ = id
    }

    private func correspondentID(of title: String, _ id: UUID, in store: ProcessingStore) throws -> UUID? {
        try ModelContext(store.container).fetch(
            FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == id })
        )
        .first { $0.title == title }?.correspondent?.instanceID
    }
}
