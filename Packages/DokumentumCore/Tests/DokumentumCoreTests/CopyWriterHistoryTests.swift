import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The writers' history events (pklnx/dokumentum-legacy#339, part 1b-W of #32; test 17): 1b-R's search index decides from the store's
/// persistent history, so each writer's save must list `modifiedAt` in the `Document` update it makes (the move and the
/// restore also `deletedAt`), and a processing write must not (it lists `processingStateRaw`). Measured on the plan
/// review for local saves and for a second container on the same file. **Not verified:** which attributes the real
/// CloudKit mirroring lists for a remote update; that is 1b-R's gap to name.
///
/// *Counter-proof:* a writer that skips `touch` fails its case.
@MainActor
struct CopyWriterHistoryTests {
    /// The attributes each `Document` update after `token` lists.
    private func documentUpdates(in container: ModelContainer, since token: DefaultHistoryToken?) throws
        -> [[AnyKeyPath]]
    {
        var descriptor = HistoryDescriptor<DefaultHistoryTransaction>(
            sortBy: [SortDescriptor(\.transactionIdentifier)])
        if let token { descriptor.predicate = #Predicate { $0.token > token } }
        var updates: [[AnyKeyPath]] = []
        for transaction in try ModelContext(container).fetchHistory(descriptor) {
            for change in transaction.changes {
                if case .update(let update as DefaultHistoryUpdate<Document>) = change {
                    updates.append(update.updatedAttributes.map { $0 as AnyKeyPath })
                }
            }
        }
        return updates
    }

    private func lists(_ updates: [[AnyKeyPath]], _ path: AnyKeyPath) -> Bool {
        updates.contains { $0.contains { $0 == path } }
    }

    private func newestToken(_ container: ModelContainer) throws -> DefaultHistoryToken? {
        try StoreSearchHistory(container: container).newestToken()
    }

    /// Two copies, the pick modified last; the other copy trashed for the restore.
    private func insert(_ store: ProcessingStore, trashed: Bool = false) throws -> UUID {
        let deletedAt = trashed ? processingStart.addingTimeInterval(-86_400) : nil
        return try TestSupport.insertCopies(
            [
                CopySpec("Other", token: copyToken(1), modifiedAt: processingStart).with { $0.deletedAt = deletedAt },
                CopySpec("Pick", token: copyToken(2), modifiedAt: processingStart.addingTimeInterval(10)).with {
                    $0.deletedAt = deletedAt
                },
            ], into: store.container)
    }

    private let now = processingStart.addingTimeInterval(hour)

    @Test func theEditorsUpdateListsModifiedAt() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try insert(store)
        let token = try newestToken(store.container)

        try DocumentEditor(context: store.container.mainContext, now: { now }).apply(.favorite(true), to: id)

        let updates = try documentUpdates(in: store.container, since: token)
        #expect(lists(updates, \Document.modifiedAt), "\(updates)")
        #expect(lists(updates, \Document.isFavorite))
    }

    @Test func theMovesUpdateListsModifiedAtAndDeletedAt() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try insert(store)
        let token = try newestToken(store.container)

        try DocumentTrash(context: store.container.mainContext, now: { now }).moveToTrash([id])

        let updates = try documentUpdates(in: store.container, since: token)
        #expect(lists(updates, \Document.modifiedAt) && lists(updates, \Document.deletedAt), "\(updates)")
    }

    @Test func theRestoresUpdateListsModifiedAtAndDeletedAt() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try insert(store, trashed: true)
        let token = try newestToken(store.container)

        try DocumentTrash(context: store.container.mainContext, now: { now }).restore([id])

        let updates = try documentUpdates(in: store.container, since: token)
        #expect(lists(updates, \Document.modifiedAt) && lists(updates, \Document.deletedAt), "\(updates)")
    }

    @Test func theRepairTouchesUpdateListsModifiedAt() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        _ = try insert(store)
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
        let token = try newestToken(store.container)

        let report = try RepairRun.perform(
            in: store.container, now: now, hasCompletedImport: true, dedupe: .never, sightings: nil)

        #expect(report.saves == 1, "\(report.passes)")
        let updates = try documentUpdates(in: store.container, since: token)
        #expect(lists(updates, \Document.modifiedAt), "\(updates)")
    }

    /// A processing write lists `processingStateRaw` and no `modifiedAt`: it never touches.
    @Test func aProcessingWriteListsNoModifiedAt() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        _ = try store.insert(device: deviceA, claimedAt: processingStart)
        let token = try newestToken(store.container)

        let report = await store.queue(deviceA, clock: TestClock()).run()

        #expect(report.done == 1)
        let updates = try documentUpdates(in: store.container, since: token)
        #expect(lists(updates, \Document.processingStateRaw), "\(updates)")
        #expect(!lists(updates, \Document.modifiedAt), "\(updates)")
    }
}
