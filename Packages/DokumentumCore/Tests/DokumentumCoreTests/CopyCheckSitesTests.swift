import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The remaining sites of the plan's table that meet one copy (pklnx/dokumentum-legacy#339, part 1b-W of #32; tests 1, 2, 10, 11 and 16): the
/// archive exporter, `ArchiveImporter.unit`, `ReminderStoreReader`, `DocumentImporter.existingDocument` and
/// `SpotlightStoreReader.contents`. The fixtures are those of `CopyPickSitesTests`; each row names its counter-proof.
struct CopyCheckSitesTests {
    typealias Fixture = CopyPickSitesTests.Fixture
    typealias F = ArchiveExportFixtures

    // MARK: The exporter (test 1, test 2, test 11)

    /// The folder holds one record per `instanceID`, and it is the pick's. *Counter-proof:* `RowRecords.oldestFirst` in
    /// `writeDocument` writes the oldest copy for the first fixture, the store's first row for the second.
    @Test(arguments: Fixture.allCases)
    func theExporterWritesThePick(fixture: Fixture) async throws {
        let container = try TestSupport.makeContainer()
        let (rows, pick) = fixture.specs
        let id = try TestSupport.insertCopies(rows, into: container)

        let (report, _) = try await F.export(container)

        let written = try F.documents(in: report.folder)
        #expect(written.count == 1)
        #expect(written[id.uuidString]?.json["title"] as? String == pick)
    }

    /// The document order stays `keeperOrder` (`createdAt`, then `instanceID`) **of the pick**, one folder per
    /// `instanceID`: a document whose hidden copy is the oldest keeps the position of its pick. *Counter-proof:* an order
    /// by `instanceID`, or by the oldest copy's `createdAt`, fails it.
    @Test func thePlanKeepsTheKeeperOrderOfThePicks() throws {
        let container = try TestSupport.makeContainer()
        func id(_ number: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))! }
        let start = processingStart
        try TestSupport.insertCopies(
            [CopySpec("y", token: copyToken(1), createdAt: start)], into: container, instanceID: id(2))
        try TestSupport.insertCopies(
            [
                CopySpec("z old", token: copyToken(1), modifiedAt: start, createdAt: start.addingTimeInterval(-5)),
                CopySpec(
                    "z", token: copyToken(2), modifiedAt: start.addingTimeInterval(50),
                    createdAt: start.addingTimeInterval(10)),
            ], into: container, instanceID: id(3))
        try TestSupport.insertCopies(
            [CopySpec("x", token: copyToken(1), createdAt: start.addingTimeInterval(20))], into: container,
            instanceID: id(1))

        #expect(try ArchiveExporter.plan(in: container).documents == [id(2), id(3), id(1)])
    }

    /// The pick links no file or text, another copy does: the other copy's records are written, in pick order, and the
    /// document is not listed as missing a PDF. *Counter-proof:* without the fallback the report lists the PDF.
    @Test func theExporterTakesAFileFromAnotherCopyWhenThePickHasNone() async throws {
        let container = try TestSupport.makeContainer()
        let pdf = TestPDF.make(pages: ["Seite"])
        let id = try TestSupport.insertCopies(
            [
                CopySpec("Hidden", token: copyToken(1), modifiedAt: processingStart).with {
                    $0.pdf = pdf
                    $0.extractedText = "Kopie"
                },
                CopySpec("Pick", token: copyToken(2), modifiedAt: processingStart.addingTimeInterval(10)).with {
                    $0.file = false
                    $0.text = false
                },
            ], into: container)

        let (report, _) = try await F.export(container)

        let written = try #require(try F.documents(in: report.folder)[id.uuidString])
        #expect(written.json["title"] as? String == "Pick")
        let folder = report.folder.appending(path: "documents").appending(path: written.name)
        #expect(try Data(contentsOf: folder.appending(path: "document.pdf")) == pdf)
        #expect(try String(contentsOf: folder.appending(path: "text.txt"), encoding: .utf8) == "Kopie")
        #expect(report.withoutPDF.isEmpty && report.withoutText.isEmpty)
    }

    // MARK: ArchiveImporter.unit (test 1)

    /// The unit reads the trash state of the **pick**: the pick is in the Trash, the other copy live, and the archive's
    /// document is live: `.presentInTrash`. *Counter-proof:* the oldest copy or the first row (live here) gives `.present`.
    @Test(arguments: [Fixture.lastModified, .smallerTokenInsertedSecond])
    func theImporterReadsThePicksTrashState(fixture: Fixture) async throws {
        let source = try TestSupport.makeContainer()
        let sourceID = try TestSupport.insertCopies([CopySpec("Archived")], into: source)
        let archive = try await ArchiveImportFixtures.archive(of: source)
        let record = try #require(
            try ArchiveFolder.read(at: archive).documents.first { $0.record.instanceID == sourceID }
        )
        .record

        let store = try TestSupport.makeContainer()
        let (rows, _) = fixture.specs
        let trashedAt = processingStart.addingTimeInterval(-86_400)
        // The pick is the second-inserted copy in both fixtures; it is trashed and the other copy is live.
        let specs = rows.enumerated().map { index, spec in
            spec.with { if index == rows.count - 1 { $0.deletedAt = trashedAt } }
        }
        try TestSupport.insertCopies(specs, into: store, instanceID: sourceID)

        let unit = try ArchiveImporter.unit(for: record, isFirst: true, in: ModelContext(store))

        #expect(unit == .presentInTrash)
    }

    // MARK: Test 10, ArchiveImporter.oldest stays

    private struct Record {
        var instanceID: UUID
        var createdAt: Date
        var modifiedAt: Date
        var name: String
    }

    /// Records of one folder that share an `instanceID`: the oldest `createdAt` is taken, and on a tie the first in the
    /// file; no token and no `modifiedAt` is read (archive records have no token, and the format's rule is a pure function
    /// of the folder). The record with the oldest `createdAt` has the **earlier** `modifiedAt`. *Counter-proof:* an
    /// `oldest` that picks the last modified record fails it.
    @Test func theArchivesOldestRuleReadsNoTokenAndNoModifiedAt() {
        let id = UUID()
        let start = processingStart
        let records = [
            Record(instanceID: id, createdAt: start, modifiedAt: start.addingTimeInterval(100), name: "oldest"),
            Record(
                instanceID: id, createdAt: start.addingTimeInterval(60), modifiedAt: start.addingTimeInterval(200),
                name: "younger"),
        ]
        #expect(ArchiveImporter.oldest(records, \.instanceID, \.createdAt).map(\.name) == ["oldest"])
        let tied = [
            Record(
                instanceID: id, createdAt: start, modifiedAt: start.addingTimeInterval(200), name: "first in the file"),
            Record(instanceID: id, createdAt: start, modifiedAt: start.addingTimeInterval(100), name: "second"),
        ]
        #expect(ArchiveImporter.oldest(tied, \.instanceID, \.createdAt).map(\.name) == ["first in the file"])
    }

    // MARK: ReminderStoreReader (test 1)

    @Test(arguments: Fixture.allCases)
    func theReminderReaderReadsThePick(fixture: Fixture) async throws {
        let container = try TestSupport.makeContainerOnDisk()
        let (rows, pick) = fixture.specs
        let id = try TestSupport.insertCopies(rows.map { $0.with { $0.deadlineDay = "2026-11-27" } }, into: container)

        let read = try ReminderStoreReader.read(in: container)

        #expect(read.map(\.instanceID) == [id])
        #expect(read.first?.title == pick)
    }

    // MARK: DocumentImporter.existingDocument (test 16)

    /// Two copies with the same hash and different titles: the title and the trash state are the pick's. The choice
    /// between two different documents with the hash stays `createdAt` (the oldest row, here the single document
    /// "Older document"). The oldest row of the copied document has the **earlier** `modifiedAt` (N9). *Counter-proof:*
    /// the title of the oldest row fails the first expectation.
    @Test func theDuplicateCheckReportsThePick() throws {
        let container = try TestSupport.makeContainer()
        let hash = String(repeating: "ab", count: 32)
        let trashedAt = processingStart.addingTimeInterval(-86_400)
        let copied = try TestSupport.insertCopies(
            [
                CopySpec(
                    "Copy, hidden", token: copyToken(1), modifiedAt: processingStart.addingTimeInterval(100),
                    createdAt: processingStart
                )
                .with { $0.contentHash = hash },
                CopySpec(
                    "Copy, pick", token: copyToken(2), modifiedAt: processingStart.addingTimeInterval(200),
                    createdAt: processingStart.addingTimeInterval(60)
                )
                .with {
                    $0.contentHash = hash
                    $0.deletedAt = trashedAt
                },
            ], into: container)
        let context = ModelContext(container)
        let moment = TrashRetention.Moment.system(now: processingStart)

        let found = try DocumentImporter.existingDocument(withHash: hash, in: context, at: moment)

        #expect(found == .duplicate(of: copied, title: "Copy, pick", isTrashed: true))

        // Another document with the hash, older than every row of the copied one: it wins the choice between documents.
        let older = try TestSupport.insertCopies(
            [
                CopySpec("Older document", token: copyToken(1), createdAt: processingStart.addingTimeInterval(-10)).with
                { $0.contentHash = hash }
            ],
            into: container)
        let oldest = try DocumentImporter.existingDocument(withHash: hash, in: ModelContext(container), at: moment)
        #expect(oldest == .duplicate(of: older, title: "Older document", isTrashed: false))
    }

    // MARK: SpotlightStoreReader.contents (test 1)

    @Test(arguments: Fixture.allCases)
    func theSpotlightContentsAreThePicks(fixture: Fixture) throws {
        let container = try TestSupport.makeContainerOnDisk()
        let (rows, pick) = fixture.specs
        let id = try TestSupport.insertCopies(
            rows.map { $0.with { $0.extractedText = "text of \($0.title)" } }, into: container)

        let contents = try SpotlightStoreReader.contents(of: [id], in: ModelContext(container))

        #expect(contents[id]?.text == "text of \(pick)")
    }
}
