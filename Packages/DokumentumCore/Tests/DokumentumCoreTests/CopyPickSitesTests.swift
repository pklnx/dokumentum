import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// **Every writer site meets the same copy** (pklnx/dokumentum-legacy#339, part 1b-W of #32; test 1): one row per changed site of the plan's
/// table, each run on two fixtures. A site that returns a row says which copy it met, by title; the sites that return
/// no row (the scans, `forgetCounters`, `OpenDocuments`, `refusal`) are in `CopyScanTests` and
/// `DocumentEditorSerialNumberTests`, where the copies differ in the field the site reads (delta N7).
///
/// - **Fixture (i):** different titles, `modifiedAt` opposite to the token order and to the insertion order, and the
///   copy modified last also has the later `createdAt`. A reverted site, which picks the oldest `createdAt`, picks
///   the other copy for certain.
/// - **Fixture (ii):** copies equal in everything but the token. The smaller token is on the second-inserted copy, and
///   both insertion orders run: a reverted site keeps the first row the store returns (the first-inserted one in 20 of
///   20 probes), which then is never the pick.
///
/// *Counter-proof per site:* revert that site (oldest `createdAt`, or the first row) and its row fails, named in the
/// hand-back.
struct CopyPickSitesTests {
    enum Fixture: String, CaseIterable, CustomStringConvertible {
        /// Different dates, opposite to the tokens and to the insertion order.
        case lastModified
        /// Equal dates, the smaller token on the second-inserted row.
        case smallerTokenInsertedSecond
        /// The same, in the other insertion order.
        case smallerTokenInsertedFirst

        var description: String { rawValue }

        /// The copies in insertion order, and the title of the pick.
        var specs: (rows: [CopySpec], pick: String) {
            let start = processingStart
            switch self {
            case .lastModified:
                return (
                    [
                        CopySpec(
                            "First", token: copyToken(1), modifiedAt: start.addingTimeInterval(100), createdAt: start),
                        CopySpec(
                            "Last", token: copyToken(2), modifiedAt: start.addingTimeInterval(200),
                            createdAt: start.addingTimeInterval(60)),
                    ], "Last"
                )
            case .smallerTokenInsertedSecond:
                return ([CopySpec("First", token: copyToken(2)), CopySpec("Second", token: copyToken(1))], "Second")
            case .smallerTokenInsertedFirst:
                return ([CopySpec("First", token: copyToken(1)), CopySpec("Second", token: copyToken(2))], "First")
            }
        }
    }

    /// The sites of the table that return a row, and what each says about the copy it met.
    enum Site: String, CaseIterable, CustomStringConvertible {
        case fetchDocuments, rowStateRead, processingQueueFetch, repairStoreRead, repairStoreTouched

        var description: String { rawValue }

        func title(of id: UUID, in container: ModelContainer) throws -> String? {
            let key = RowKey(entity: .document, instanceID: id)
            switch self {
            case .fetchDocuments:
                return try RowRecords.fetchDocuments([id], in: ModelContext(container)).first?.title
            case .rowStateRead:
                guard case .document(let row)? = try RowState.read([key], in: container)[key] else { return nil }
                return row.title
            case .processingQueueFetch:
                return try ProcessingQueue.fetch(id, in: ModelContext(container))?.title
            case .repairStoreRead:
                return try RepairStore.read(in: ModelContext(container)).records.documents[id]?.title
            case .repairStoreTouched:
                let plan = RepairPlan([.repoint(reference: .correspondent(document: id), from: UUID(), to: UUID())])
                return try RepairStore.touched(by: plan, in: ModelContext(container)).records.documents[id]?.title
            }
        }
    }

    @Test(arguments: Site.allCases, Fixture.allCases)
    func aSiteMeetsThePick(site: Site, fixture: Fixture) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let (rows, pick) = fixture.specs
        let id = try TestSupport.insertCopies(rows, into: store.container)

        #expect(try site.title(of: id, in: store.container) == pick)
    }

    /// The writers of the table: the editor, the trash move and the restore. Each asserts the **write**: the pick's row
    /// changes (`modifiedAt` is touched), and no other row does. The move and the restore set `deletedAt` on every copy
    /// they set it on today, but touch only the pick (test 1's editor row, test 6).
    enum Writer: String, CaseIterable, CustomStringConvertible {
        case editor, moveToTrash, restore

        var description: String { rawValue }

        struct Changed: Equatable {
            var modifiedAt: Set<String>
            var deletedAt: Set<String>
            var isFavorite: Set<String>
        }

        /// Writes the document and returns the titles of the rows that changed, per field.
        @MainActor
        func write(_ id: UUID, in container: ModelContainer) throws -> Changed {
            let before = try TestSupport.rows(of: id, in: container)
            let now = processingStart.addingTimeInterval(hour)
            switch self {
            case .editor:
                try DocumentEditor(context: container.mainContext, now: { now }).apply(.favorite(true), to: id)
            case .moveToTrash:
                try DocumentTrash(context: container.mainContext, now: { now }).moveToTrash([id])
            case .restore:
                try DocumentTrash(context: container.mainContext, now: { now }).restore([id])
            }
            let after = try TestSupport.rows(of: id, in: container)
            func changed(_ field: (CopyRow) -> some Equatable) -> Set<String> {
                Set(after.filter { field(before[$0.key]!) != field($0.value) }.keys)
            }
            return Changed(
                modifiedAt: changed(\.modifiedAt), deletedAt: changed(\.deletedAt), isFavorite: changed(\.isFavorite))
        }
    }

    @MainActor
    @Test(arguments: Writer.allCases, Fixture.allCases)
    func aWriterWritesThePickAndNoOtherCopy(writer: Writer, fixture: Fixture) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let (rows, pick) = fixture.specs
        // The restore needs trashed copies, within the Trash's 30 days.
        let trashed = processingStart.addingTimeInterval(-86_400)
        let id = try TestSupport.insertCopies(
            writer == .restore ? rows.map { $0.with { $0.deletedAt = trashed } } : rows, into: store.container)

        let changed = try writer.write(id, in: store.container)

        #expect(changed.modifiedAt == [pick], "the write touches the pick only")
        switch writer {
        case .editor: #expect(changed.isFavorite == [pick] && changed.deletedAt.isEmpty)
        case .moveToTrash, .restore:
            #expect(changed.deletedAt == Set(rows.map(\.title)), "every copy that changes state gets deletedAt")
            #expect(changed.isFavorite.isEmpty)
        }
    }
}
