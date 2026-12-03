import DokumentumCoreTestSupport
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The SQL the indexer's reads run (plan of pklnx/dokumentum-legacy#7, Tests): the metadata re-read of every event never touches the
/// tables of texts, PDFs or thumbnails, and an update after one text write reads that one text row by key, never
/// the whole table. Synchronous on purpose (`SQLLog` records one thread); `swift test` only, where the SQL can be
/// read.
struct SearchIndexerSQLTests {
    static let largeTables = ["ZDOCUMENTTEXT", "ZDOCUMENTFILE", "ZDOCUMENTTHUMBNAIL"]

    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func theMetadataReadReadsNoLargeTable() async throws {
        let container = try TestSupport.makeContainerOnDisk()
        try SearchStore.insert(
            title: "Rechnung", text: "Steuer", correspondent: "Finanzamt", tags: ["Haus"], in: container)
        try SearchStore.insert(title: "Brief", text: "Damen", in: container)

        let recording = try SQLLog.Recording()
        let fields = try SearchStoreReader.metadata(in: ModelContext(container))
        let statements = try await recording.statements()

        #expect(fields.count == 2)
        #expect(statements.contains { $0.contains("FROM ZDOCUMENT t0") }, "no SELECT on ZDOCUMENT: \(statements)")
        for statement in statements {
            for table in Self.largeTables {
                #expect(!SQLLog.statement(statement, names: table), "\(statement)")
            }
        }
    }

    /// The update path after one text write: the history since the token, then the changed row by key.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func anUpdateReadsTheChangedTextRowByKeyOnly() async throws {
        let container = try TestSupport.makeContainerOnDisk()
        var documents: [UUID] = []
        for number in 0..<5 {
            documents.append(try SearchStore.insert(title: "Akte \(number)", text: "alt \(number)", in: container))
        }
        let history = StoreSearchHistory(container: container)
        let token = try history.newestToken()
        try SearchStore.setText("neu", of: documents[2], in: container)

        let recording = try SQLLog.Recording()
        let (changes, newest) = try history.changes(since: token)
        let ids = changes.compactMap { change -> PersistentIdentifier? in
            if case .upsert(let id) = change { id } else { nil }
        }
        let rows = try SearchStoreReader.texts(ids, in: ModelContext(container))
        _ = try SearchStoreReader.metadata(in: ModelContext(container))
        let statements = try await recording.statements()

        #expect(newest != nil && newest != token)
        #expect(rows.map(\.text) == ["neu"])
        let textReads = statements.filter { SQLLog.statement($0, names: "ZDOCUMENTTEXT") && $0.contains("SELECT") }
        #expect(!textReads.isEmpty, "no SELECT on ZDOCUMENTTEXT: \(statements)")
        for statement in textReads {
            #expect(statement.contains("WHERE"), "an unkeyed read of the text table: \(statement)")
            #expect(statement.contains("Z_PK"), "a read of the text table not by key: \(statement)")
        }
        for statement in statements {
            #expect(!SQLLog.statement(statement, names: "ZDOCUMENTFILE"), "\(statement)")
            #expect(!SQLLog.statement(statement, names: "ZDOCUMENTTHUMBNAIL"), "\(statement)")
        }
    }

    /// The owner decision (pklnx/dokumentum-legacy#344, review B2): the light read reads the `Document` rows of the changed documents'
    /// `instanceID`s with their text link, and **no** text, file or thumbnail row, for an edit of a document without
    /// copies, of the owner, and of a copy that is not the owner. *Counter-proof:* reading the linked text's
    /// `extractedText` in `ownerChoices` fails it on the text table.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func theOwnerDecisionReadsNoTextRow() async throws {
        let container = try TestSupport.makeContainerOnDisk()
        let single = try SearchStore.insert(title: "Einzeln", text: "einzelwort", in: container)
        let copies = try TestSupport.insertCopies(
            [
                SearchIndexerOwnerTests.copy("A", token: 1, modifiedAt: 10, text: "alphawort"),
                SearchIndexerOwnerTests.copy("B", token: 2, modifiedAt: 0, text: "betawort"),
            ], into: container)
        let history = StoreSearchHistory(container: container)
        let token = try history.newestToken()
        let later = SearchIndexerOwnerTests.start.addingTimeInterval(50)
        try SearchStore.edit(single, in: container) { $0.modifiedAt = later }
        try TestSupport.edit("A", of: copies, in: container) { document, _ in document.modifiedAt = later }
        try TestSupport.edit("B", of: copies, in: container) { document, _ in document.modifiedAt = later }

        let recording = try SQLLog.Recording()
        let (changes, _) = try history.changes(since: token)
        let documents = changes.compactMap { change -> PersistentIdentifier? in
            if case .documentCopies(let id) = change { id } else { nil }
        }
        let choices = try SearchStoreReader.ownerChoices(
            ofDocuments: documents, instances: [], owners: [:], in: ModelContext(container))
        let statements = try await recording.statements()

        #expect(Set(documents).count == 3, "each edit lists modifiedAt: \(changes)")
        #expect(Set(choices.map(\.instanceID)) == [single, copies])
        #expect(statements.contains { $0.contains("FROM ZDOCUMENT t0") }, "no SELECT on ZDOCUMENT: \(statements)")
        for statement in statements {
            for table in Self.largeTables {
                #expect(!SQLLog.statement(statement, names: table), "\(statement)")
            }
        }
    }
}
