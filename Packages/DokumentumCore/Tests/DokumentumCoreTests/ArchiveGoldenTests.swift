import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The archive folder is byte for byte what it was before the copy-order token (pklnx/dokumentum-legacy#335, schema V5): a seeded store is
/// exported and compared with the committed folder `ArchiveGolden/`, which was made by the build before V5, so a
/// field a later schema adds never reaches the format by accident. A deliberate format change replaces the golden
/// folder: run this test with `DOKUMENTUM_ARCHIVE_GOLDEN_DIRECTORY=<folder>`, which writes the export's files there
/// instead of comparing, and copy them into `ArchiveGolden/`.
struct ArchiveGoldenTests {
    typealias F = ArchiveExportFixtures

    /// A text-only stand-in for a PDF: the exporter writes the bytes as they are.
    static let pdf = Data(
        """
        %PDF-1.4
        1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        2 0 obj << /Type /Pages /Kids [] /Count 0 >> endobj
        trailer << /Root 1 0 R >>
        %%EOF

        """.utf8)

    private static func uuid(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))!
    }

    /// Fixed identifiers, dates and values in every entity, so two runs write the same bytes.
    static func seed(_ container: ModelContainer) throws {
        let context = ModelContext(container)
        let created = Date(timeIntervalSince1970: 1_700_000_000.123)
        let modified = Date(timeIntervalSince1970: 1_700_000_500.456)

        let parent = DokumentumCore.Tag(name: "Haus", createdAt: created)
        (parent.id, parent.instanceID) = (uuid(1), uuid(2))
        let child = DokumentumCore.Tag(name: "Strom", createdAt: created)
        (child.id, child.instanceID) = (uuid(3), uuid(4))
        (child.colorHex, child.parent, child.matchModeRaw, child.matchPattern) = (
            "#FF0000", parent, "any", "Strom Zähler"
        )
        let correspondent = Correspondent(name: "Stadtwerke Musterstadt-Süd", createdAt: created)
        (correspondent.id, correspondent.instanceID) = (uuid(5), uuid(6))
        (correspondent.matchModeRaw, correspondent.matchPattern) = ("exact", "Stadtwerke")
        let type = DocumentType(name: "Rechnung", createdAt: created)
        (type.id, type.instanceID) = (uuid(7), uuid(8))
        let view = SavedView(
            name: "Strom", filter: #"{"text":"strom","tokens":[],"v":1}"#, sortOrder: 1_024, createdAt: created)
        (view.id, view.instanceID) = (uuid(9), uuid(10))

        let bill = Document(title: "Stromrechnung 11/2026", createdAt: created)
        (bill.id, bill.instanceID, bill.modifiedAt) = (uuid(11), uuid(12), modified)
        (bill.isInbox, bill.pageCount, bill.fileSize) = (false, 1, pdf.count)
        (bill.textSourceRaw, bill.processingStateRaw, bill.originalFileName) = ("vision", "done", "Scan 12.pdf")
        (bill.deadlineDay, bill.deadlineLabel, bill.notes) = ("2026-12-01", "Pay", "Notiz **eins**")
        (bill.isFavorite, bill.archiveSerialNumber) = (true, 42)
        (bill.correspondent, bill.documentType, bill.tags) = (correspondent, type, [child, parent])
        bill.file = DocumentFile(documentID: bill.id, pdfData: pdf, createdAt: created)
        bill.file?.id = uuid(13)
        bill.file?.instanceID = uuid(14)
        bill.text = DocumentText(documentID: bill.id, extractedText: "Strom 11/2026", createdAt: created)
        bill.text?.id = uuid(15)
        bill.text?.instanceID = uuid(16)

        let trashed = Document(title: "Alte Notiz", createdAt: created)
        (trashed.id, trashed.instanceID) = (uuid(17), uuid(18))
        trashed.deletedAt = modified

        for model in [bill, trashed] as [any PersistentModel] { context.insert(model) }
        for model in [parent, child, correspondent, type, view] as [any PersistentModel] { context.insert(model) }
        try context.save()
    }

    @Test func theExportIsByteForByteTheCommittedFolder() async throws {
        let container = try TestSupport.makeContainer()
        try Self.seed(container)
        let report = try await F.export(container).report
        let exported = try ArchiveImportFixtures.files(in: report.folder)

        if let target = ProcessInfo.processInfo.environment["DOKUMENTUM_ARCHIVE_GOLDEN_DIRECTORY"] {
            for (path, data) in exported {
                let url = URL(filePath: target).appending(path: path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            }
            return
        }

        let golden = try #require(Bundle.module.url(forResource: "ArchiveGolden", withExtension: nil))
        let committed = try ArchiveImportFixtures.files(in: golden)
        #expect(!committed.isEmpty)
        #expect(Set(exported.keys) == Set(committed.keys))
        for path in committed.keys.sorted() where exported[path] != committed[path] {
            Issue.record("\(path) differs from the committed golden file")
        }
    }
}
