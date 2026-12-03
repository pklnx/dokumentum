import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import Foundation
import SwiftData
import Synchronization
import Testing

/// The trash purge on a store on disk (pklnx/dokumentum-legacy#16, part 1b; plan §1, Tests): what goes and what stays, copies sharing an
/// `instanceID` (B2), batches of 50, idempotence, two purgers at once, a failed save, and the sightings.
struct TrashPurgerTests {
    private struct Planted: Error {}

    /// A due document goes with its linked file, thumbnail and text; a file and a text that are not linked stay as
    /// orphans, as with Empty Trash.
    @Test func aDueDocumentGoesWithItsLinkedBlobs() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try store.insert(deletedAt: purgeStart)
        let context = ModelContext(store.container)
        context.insert(DocumentFile(documentID: UUID(), pdfData: Data(count: 10)))
        context.insert(DocumentText(documentID: UUID(), extractedText: "orphan"))
        try context.save()
        try store.see(at: purgeStart)
        #expect(try store.blobCounts() == [2, 1, 2])

        let report = try store.perform()
        #expect(report.deleted == 1)
        #expect(report.saves == 1)
        #expect(try store.documents()[id] == nil)
        #expect(try store.blobCounts() == [1, 0, 1], "the orphans stay")
    }

    /// Not yet due, untrashed, and a live document sharing the trashed one's `id` (#15 item 1's case): all stay.
    /// Counter-proof: drop the `deletedAt != nil` filter, and the untrashed documents go.
    @Test func whatIsNotDueOrNotTrashedStays() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let due = try store.insert(title: "Due", deletedAt: purgeStart)
        let notYet = try store.insert(title: "Not yet", deletedAt: purgeStart.addingTimeInterval(10 * purgeDay))
        let live = try store.insert(title: "Live", deletedAt: nil)
        // A live document with the same `id` as the due one.
        let context = ModelContext(store.container)
        let dueID = try #require(try context.fetch(FetchDescriptor<Document>()).first { $0.title == "Due" }?.id)
        let twin = Document(id: dueID, title: "Twin", createdAt: purgeStart)
        context.insert(twin)
        try context.save()
        try store.see(at: purgeStart)

        let report = try store.perform()
        #expect(report.trashed == 2)
        #expect(report.deleted == 1)
        let remaining = try store.documents()
        #expect(remaining[due] == nil)
        #expect(remaining[notYet]?.trashed == true)
        #expect(remaining[live]?.trashed == false)
        #expect(remaining.values.contains { $0.title == "Twin" && !$0.trashed })
        #expect(report.nextWake == purgeStart.addingTimeInterval(47 * purgeDay))
    }

    /// Copies (B2), case 1: the live copy is the pick (the oldest, and modified last), a younger copy is trashed and due.
    /// The younger one is purged and the live one stays. Counter-proof: re-check through `RowState.read` (it keeps the pick,
    /// the live copy here), and nothing is purged.
    @Test func aTrashedYoungerCopyGoesAndTheLiveOldestStays() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let shared = UUID()
        let oldest = try store.insert(title: "Oldest", created: purgeStart, deletedAt: nil, instanceID: shared)
        let younger = try store.insert(
            title: "Younger", created: purgeStart.addingTimeInterval(60), deletedAt: purgeStart, instanceID: shared)
        try store.write(oldest) { $0.modifiedAt = purgeStart.addingTimeInterval(500) }
        try store.see(at: purgeStart)

        let report = try store.perform()
        #expect(report.deleted == 1)
        #expect(report.skippedAsChanged == 0)
        let remaining = try store.documents()
        #expect(remaining[younger] == nil)
        #expect(remaining[oldest]?.trashed == false)
    }

    /// Copies (B2), case 2: the oldest copy is trashed and due, a younger copy is trashed and not due. Only the
    /// oldest is purged. Counter-proof: delete by `instanceID` with `deletedAt != nil`, and the younger one goes too.
    @Test func aDueCopyNeverTakesAYoungerCopyThatIsNotDue() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let shared = UUID()
        let oldest = try store.insert(title: "Oldest", created: purgeStart, deletedAt: purgeStart, instanceID: shared)
        let youngerTrashedAt = purgeStart.addingTimeInterval(20 * purgeDay)
        let younger = try store.insert(
            title: "Younger", created: purgeStart.addingTimeInterval(60), deletedAt: youngerTrashedAt,
            instanceID: shared)
        try store.see(at: purgeStart)

        let report = try store.perform()
        #expect(report.deleted == 1)
        let remaining = try store.documents()
        #expect(remaining[oldest] == nil)
        #expect(remaining[younger]?.trashed == true)
        #expect(try store.blobCounts() == [1, 1, 1], "the younger copy keeps its file, thumbnail and text")
        #expect(report.nextWake == youngerTrashedAt.addingTimeInterval(37 * purgeDay))
    }

    /// At most 50 per save, and all of them over several batches. Counter-proof: save once for all batches, and the
    /// batch sizes are one 120.
    @Test func atMostFiftyPerSaveAndAllOverSeveralBatches() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        for index in 0..<120 {
            try store.insert(title: "\(index)", deletedAt: purgeStart, blobs: index.isMultiple(of: 10))
        }
        try store.see(at: purgeStart)
        let batches = HookCount()

        let report = try store.perform(hooks: TrashPurge.Hooks(beforeSave: { batches.record($0) }))
        #expect(batches.all.map(\.count) == [50, 50, 20])
        #expect(report.saves == 3)
        #expect(report.deleted == 120)
        #expect(try store.documents().isEmpty)
        #expect(try store.blobCounts() == [0, 0, 0])
    }

    /// A second run finds nothing due and saves nothing.
    @Test func aSecondRunDeletesAndSavesNothing() async throws {
        let store = try PurgeStore()
        defer { store.remove() }
        try store.insert(deletedAt: purgeStart)
        try store.insert(deletedAt: purgeStart.addingTimeInterval(20 * purgeDay))
        try store.see(at: purgeStart)

        let first = try await store.run()
        #expect(first.deleted == 1)
        let saves = HookCount()
        let second = try await store.run(hooks: TrashPurge.Hooks(beforeSave: { saves.record($0) }))
        #expect(second.deleted == 0)
        #expect(second.saves == 0)
        #expect(second.due == 0)
        #expect(saves.all.isEmpty, "no save was attempted")
    }

    /// Two purgers on the same store at once (two windows' runs, or the other device's purge arriving): the second
    /// runs whole inside the first's window, before its re-check and between its re-check and its save. Each
    /// document is deleted once, and neither reports an error.
    @Test(arguments: [false, true])
    func twoPurgersAtOnceDeleteEachDocumentOnce(insideTheSaveWindow: Bool) throws {
        let store = try PurgeStore()
        defer { store.remove() }
        for index in 0..<3 { try store.insert(title: "\(index)", deletedAt: purgeStart) }
        try store.see(at: purgeStart)
        let inner = MutexBox<TrashPurgeReport?>(nil)
        let innerFailure = MutexBox<String?>(nil)
        let other: @Sendable ([PersistentIdentifier]) -> Void = { _ in
            guard inner.value == nil else { return }
            do {
                let report = try store.perform()
                inner.mutate { $0 = report }
            } catch {
                innerFailure.mutate { $0 = "\(error)" }
            }
        }
        let hooks =
            insideTheSaveWindow ? TrashPurge.Hooks(beforeSave: other) : TrashPurge.Hooks(beforeRecheck: other)

        let outer = try store.perform(hooks: hooks)
        let innerReport = try #require(inner.value)
        #expect(innerFailure.value == nil)
        #expect(innerReport.deleted == 3)
        #expect(outer.failedBatches == 0, "\(outer)")
        if insideTheSaveWindow {
            #expect(outer.deleted + outer.gone == 3, "\(outer)")
        } else {
            #expect(outer.gone == 3, "\(outer)")
            #expect(outer.deleted == 0)
        }
        #expect(try store.documents().isEmpty)
        #expect(try store.blobCounts() == [0, 0, 0])
    }

    /// A failed save rolls its batch back and deletes nothing; the sightings are kept; the next run deletes.
    @Test func aFailedSaveDeletesNothingAndTheNextRunDeletes() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try store.insert(deletedAt: purgeStart)
        try store.see(at: purgeStart)
        let before = store.sightings.all

        let failed = try store.perform(hooks: TrashPurge.Hooks(save: { _ in throw Planted() }))
        #expect(failed.failedBatches == 1)
        #expect(failed.deleted == 0)
        #expect(try store.documents()[id]?.trashed == true)
        #expect(try store.blobCounts() == [1, 1, 1])
        #expect(store.sightings.all == before, "the sightings are kept")

        let retried = try store.perform()
        #expect(retried.deleted == 1)
        #expect(try store.documents()[id] == nil)
    }

    /// The first run sees a document whose `deletedAt` is a year old (a fresh install, a slow clock): it keeps it 37
    /// days from now, and records the sighting.
    @Test func aDocumentFirstSeenNowIsKeptThirtySevenDaysFromNow() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let deletedAt = purgeStart.addingTimeInterval(-365 * purgeDay)
        let id = try store.insert(deletedAt: deletedAt)

        let first = try store.perform(at: purgeStart)
        #expect(first.deleted == 0)
        #expect(first.nextWake == purgeStart.addingTimeInterval(37 * purgeDay))
        let instanceID = try #require(try store.documents()[id]?.instanceID)
        #expect(store.sightings.all == [TrashSighting.Key(instanceID: instanceID, deletedAt: deletedAt): purgeStart])
        #expect(try store.perform(at: purgeStart.addingTimeInterval(37 * purgeDay - 1)).deleted == 0)
        #expect(try store.perform(at: purgeStart.addingTimeInterval(37 * purgeDay)).deleted == 1)
    }

    /// Sightings are pruned for gone and restored documents; a document trashed again gets a new one.
    @Test func sightingsArePrunedForGoneAndRestoredDocuments() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let gone = try store.insert(title: "Gone", deletedAt: purgeStart)
        let restored = try store.insert(title: "Restored", deletedAt: purgeStart)
        let retrashed = try store.insert(title: "Again", deletedAt: purgeStart)
        let now = purgeStart.addingTimeInterval(purgeDay)
        _ = try store.perform(at: now)
        #expect(store.sightings.all.count == 3)

        let context = ModelContext(store.container)
        let all = try context.fetch(FetchDescriptor<Document>())
        for document in all {
            switch document.persistentModelID {
            case gone: context.delete(document)
            case restored: document.deletedAt = nil
            case retrashed: document.deletedAt = now
            default: break
            }
        }
        try context.save()
        let later = now.addingTimeInterval(purgeDay)
        _ = try store.perform(at: later)
        let instanceID = try #require(try store.documents()[retrashed]?.instanceID)
        #expect(store.sightings.all == [TrashSighting.Key(instanceID: instanceID, deletedAt: now): later])
    }

    /// The modes in a real run: `.never` and a shut gate delete nothing; an import an hour after the purge time
    /// opens the gate.
    @Test func theModesAndTheGateInARun() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try store.insert(deletedAt: purgeStart)
        try store.see(at: purgeStart)
        let purgeTime = purgeStart.addingTimeInterval(37 * purgeDay)

        #expect(try store.perform(mode: .never, lastImportStart: purgeDue).waiting == 1)
        #expect(try store.perform(mode: .importGate).deleted == 0)
        #expect(try store.perform(mode: .importGate, lastImportStart: purgeTime.addingTimeInterval(1_800)).deleted == 0)
        #expect(try store.documents()[id] != nil)
        #expect(try store.perform(mode: .importGate, lastImportStart: purgeTime.addingTimeInterval(3_600)).deleted == 1)
        #expect(try store.documents()[id] == nil)
    }

    /// The Debug override's interval form drives the purge too (pklnx/dokumentum-legacy#155's T-D): with 2 minutes, a document first seen
    /// when trashed is due after 4 minutes, and the gate needs an import from minute 6.
    @Test func theOverrideDrivesThePurge() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try store.insert(deletedAt: purgeStart)
        try store.see(at: purgeStart)
        let override = TrashRetention.minutes(2)
        let now = purgeStart.addingTimeInterval(10 * 60)

        #expect(try store.perform(at: purgeStart.addingTimeInterval(239), retention: override).deleted == 0)
        #expect(
            try store.perform(
                at: now, mode: .importGate, lastImportStart: purgeStart.addingTimeInterval(359), retention: override
            ).deleted == 0)
        #expect(
            try store.perform(
                at: now, mode: .importGate, lastImportStart: purgeStart.addingTimeInterval(360), retention: override
            ).deleted == 1)
        #expect(try store.documents()[id] == nil)
    }
}
