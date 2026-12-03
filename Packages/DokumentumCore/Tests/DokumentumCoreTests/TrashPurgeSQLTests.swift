import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import Foundation
import SwiftData
import Testing

/// The purge's plan reads no blob (pklnx/dokumentum-legacy#16, part 1b; plan Tests, not-verified item 4): the read of the trashed documents
/// and the sightings never name `ZDOCUMENTFILE`, `ZDOCUMENTTHUMBNAIL` or `ZDOCUMENTTEXT`; the links are read from the
/// document row by identifier. The delete's own statements (the cascade must reach the blob rows) are recorded for
/// the PR body when `DOKUMENTUM_TRASH_PURGE_SQL` names a file.
///
/// Synchronous on purpose: `SQLLog` records the statements of one thread, so the run goes through
/// `TrashPurge.perform` on the test's thread. Runs under `swift test` on macOS only (`SQLLog.isReadable`).
struct TrashPurgeSQLTests {
    static let blobTables = ["ZDOCUMENTFILE", "ZDOCUMENTTHUMBNAIL", "ZDOCUMENTTEXT"]

    /// Five trashed documents and five live ones, each with a linked 200 KB file, a thumbnail and a text, a
    /// correspondent and a tag.
    private func seed(_ store: PurgeStore) throws {
        let context = ModelContext(store.container)
        let correspondent = Correspondent(name: "Stadtwerke")
        let tag = DokumentumCore.Tag(name: "Haus")
        context.insert(correspondent)
        context.insert(tag)
        for index in 0..<10 {
            let document = Document(title: "Document \(index)", createdAt: purgeStart)
            if index < 5 { document.deletedAt = purgeStart }
            context.insert(document)
            document.correspondent = correspondent
            document.tags = [tag]
            let file = DocumentFile(documentID: document.id, pdfData: Data(count: 200_000))
            let thumbnail = DocumentThumbnail(documentID: document.id, imageData: Data(count: 20_000))
            let text = DocumentText(documentID: document.id, extractedText: String(repeating: "x", count: 1000))
            context.insert(file)
            context.insert(thumbnail)
            context.insert(text)
            (document.file, document.thumbnail, document.text) = (file, thumbnail, text)
        }
        try context.save()
    }

    /// The plan alone (nothing due: `.never`): the trashed documents' read and the sightings. Counter-proof:
    /// prefetch `file`, and a statement names `ZDOCUMENTFILE`.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func thePlanReadsNoBlobTable() async throws {
        let store = try PurgeStore()
        defer { store.remove() }
        try seed(store)

        let recording = try SQLLog.Recording()
        let report = try store.perform(mode: .never)
        let statements = try await recording.statements()

        #expect(report.trashed == 5)
        #expect(report.waiting == 0, "first seen now: not yet due")
        #expect(statements.contains { $0.contains("FROM ZDOCUMENT t0") }, "no SELECT on ZDOCUMENT: \(statements)")
        for table in Self.blobTables {
            let named = statements.filter { SQLLog.statement($0, names: table) }
            #expect(named.isEmpty, "\(table): \(named)")
        }
    }

    /// The whole run with five due documents: the re-check reads each document by its key, and the delete reaches
    /// the blob rows through the cascade. The statements go to the PR body.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func theDeleteStatementsAreRecorded() async throws {
        let store = try PurgeStore()
        defer { store.remove() }
        try seed(store)
        try store.see(at: purgeStart)

        let recording = try SQLLog.Recording()
        let report = try store.perform()
        let statements = try await recording.statements()

        #expect(report.deleted == 5)
        #expect(report.saves == 1)
        let byKey = statements.filter {
            $0.hasPrefix("SELECT") && $0.contains("FROM ZDOCUMENT t0") && $0.contains("Z_PK")
        }
        #expect(byKey.count >= 5, "the re-check reads each document by its key: \(statements)")
        #expect(statements.contains { $0.hasPrefix("DELETE FROM ZDOCUMENT ") }, "\(statements)")
        if let path = ProcessInfo.processInfo.environment["DOKUMENTUM_TRASH_PURGE_SQL"] {
            try statements.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
