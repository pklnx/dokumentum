import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import Foundation
import SwiftData
import Testing

/// Two devices on two stores (pklnx/dokumentum-legacy#16, part 1b; plan Tests, D3). A test helper copies a document's synced fields from one
/// store to the other through a context of the target, in a chosen order: the shape of an import, without CloudKit.
/// Each copy into a store records an import start for its gate. The restore is `DocumentTrash.restore`, with its
/// cutoff; the purge is `TrashPurge.perform` with the import gate.
@MainActor
struct TrashTwoStoreTests {
    static let utc = TimeZone(identifier: "UTC")!

    /// One device: its store, its sightings, and the start of its last import.
    @MainActor
    final class Device {
        let store: PurgeStore
        var lastImportStart: Date?

        init() throws {
            store = try PurgeStore()
        }

        func trash(at now: Date) -> DocumentTrash {
            DocumentTrash(
                context: ModelContext(store.container), now: { now },
                moment: { .system(now: now, timeZone: TrashTwoStoreTests.utc) })
        }

        func purge(at now: Date) throws -> TrashPurgeReport {
            try store.perform(at: now, mode: .importGate, lastImportStart: lastImportStart)
        }

        func document(_ instanceID: UUID) throws -> Document? {
            try ModelContext(store.container).fetch(FetchDescriptor<Document>()).first { $0.instanceID == instanceID }
        }
    }

    /// An import into `target` at `started`: the document's synced fields as `source` holds them now, inserted with
    /// a file, thumbnail and text if new, deleted if `source` no longer has it.
    func copy(_ instanceID: UUID, from source: Device, to target: Device, started: Date) throws {
        let context = ModelContext(target.store.container)
        context.autosaveEnabled = false
        let existing = try context.fetch(FetchDescriptor<Document>()).first { $0.instanceID == instanceID }
        if let original = try source.document(instanceID) {
            let document: Document
            if let existing {
                document = existing
            } else {
                document = Document(id: original.id, title: original.title, createdAt: original.createdAt)
                document.instanceID = instanceID
                context.insert(document)
                let file = DocumentFile(documentID: original.id, pdfData: Data(count: 100))
                let thumbnail = DocumentThumbnail(documentID: original.id, imageData: Data(count: 10))
                let text = DocumentText(documentID: original.id, extractedText: "text")
                context.insert(file)
                context.insert(thumbnail)
                context.insert(text)
                (document.file, document.thumbnail, document.text) = (file, thumbnail, text)
            }
            document.title = original.title
            document.modifiedAt = original.modifiedAt
            document.deletedAt = original.deletedAt
        } else if let existing {
            context.delete(existing)
        }
        try context.save()
        target.lastImportStart = started
    }

    func day(_ days: Double) -> Date { purgeStart.addingTimeInterval(days * purgeDay) }

    /// A trashes a document at day 0; B imports it at once. Both purges have seen it from day 0.
    func trashedOnBoth() throws -> (Device, Device, UUID) {
        let a = try Device()
        let b = try Device()
        let id = try a.store.insert(deletedAt: nil)
        let instanceID = try #require(try a.store.documents()[id]?.instanceID)
        #expect(try a.trash(at: day(0)).moveToTrash([instanceID]) == [instanceID])
        try copy(instanceID, from: a, to: b, started: day(0))
        _ = try a.purge(at: day(0))
        _ = try b.purge(at: day(0))
        return (a, b, instanceID)
    }

    @Test func aRestoreOnBBeforeExpiryThatReachesAIsNotPurgedThere() throws {
        let (a, b, instanceID) = try trashedOnBoth()
        defer {
            a.store.remove()
            b.store.remove()
        }
        // B restores on its day 29, offline; it reaches A on day 35, inside the grace.
        #expect(try b.trash(at: day(29)).restore([instanceID]) == [instanceID])
        try copy(instanceID, from: b, to: a, started: day(35))
        // A's later imports open its gate; its purge after the purge time keeps the document.
        try copy(instanceID, from: b, to: a, started: day(39))
        let report = try a.purge(at: day(40))
        #expect(report.trashed == 0)
        #expect(try a.document(instanceID)?.deletedAt == nil)
        #expect(try b.purge(at: day(40)).deleted == 0)
        #expect(try a.store.blobCounts() == [1, 1, 1])
    }

    @Test func nobodyRestoresAndBothPurge() throws {
        let (a, b, instanceID) = try trashedOnBoth()
        defer {
            a.store.remove()
            b.store.remove()
        }
        // An import on each that started an hour after the purge time (day 37).
        a.lastImportStart = day(37).addingTimeInterval(3_600)
        b.lastImportStart = day(37).addingTimeInterval(3_600)
        #expect(try a.purge(at: day(38)).deleted == 1)
        #expect(try b.purge(at: day(38)).deleted == 1)
        #expect(try a.document(instanceID) == nil)
        #expect(try b.document(instanceID) == nil)
        #expect(try a.store.blobCounts() == [0, 0, 0])
        #expect(try b.store.blobCounts() == [0, 0, 0])
    }

    /// B's restore after its expiry is refused, so there is nothing to copy: A purges. Counter-proof: `restore`
    /// without the expiry check, and the restore reaches A and keeps the document.
    @Test func aRestoreOnBAfterExpiryIsRefusedAndAPurges() throws {
        let (a, b, instanceID) = try trashedOnBoth()
        defer {
            a.store.remove()
            b.store.remove()
        }
        #expect(try b.trash(at: day(31)).restore([instanceID]) == [])
        #expect(try b.document(instanceID)?.deletedAt == day(0))
        try copy(instanceID, from: b, to: a, started: day(38))
        #expect(try a.purge(at: day(39)).deleted == 1)
        #expect(try a.document(instanceID) == nil)
    }

    /// A's purge, copied to B as a delete: B's purge then finds nothing and saves nothing.
    @Test func aPurgeCopiedToBLeavesBNothingToDo() throws {
        let (a, b, instanceID) = try trashedOnBoth()
        defer {
            a.store.remove()
            b.store.remove()
        }
        a.lastImportStart = day(37).addingTimeInterval(3_600)
        #expect(try a.purge(at: day(38)).deleted == 1)
        try copy(instanceID, from: a, to: b, started: day(38))
        #expect(try b.document(instanceID) == nil)
        let report = try b.purge(at: day(39))
        #expect(report.trashed == 0)
        #expect(report.saves == 0)
        #expect(b.store.sightings.all.isEmpty, "B's sighting is pruned")
    }
}
