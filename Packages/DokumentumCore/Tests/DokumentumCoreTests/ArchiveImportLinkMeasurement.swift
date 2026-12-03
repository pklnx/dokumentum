import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// T6 of pklnx/dokumentum-legacy#268's plan, measured and pinned: **what a save writes of a tag, correspondent or document type that
/// already is in the store when a new record is linked to it** (a document naming it, a tag taking it as its parent).
/// The import (`ArchiveImporter`) links the documents it inserts to records it must leave unchanged, and a context
/// that saves over a row changed since it read it writes back the whole row (`RowStates.swift`), so whether the
/// linked row is part of the save decides whether the importer needs the check before each save.
///
/// The result (2026-11-16, macOS 27, `swift test`): the linked record is in `changedModelsArray`, and the save runs
/// `UPDATE OR FAIL ZTAG SET Z_OPT = ? WHERE Z_PK = ? AND Z_OPT = ?` (and the same on `ZCORRESPONDENT` and
/// `ZDOCUMENTTYPE`): it writes the row's version only, under the optimistic lock. So an unchanged row keeps every
/// field, and a row that another save changed meanwhile fails the lock, which is the case the importer's check
/// before the save (`ArchiveImporter.saveChecked`) keeps from happening. If a later SDK changes this, that check is
/// the thing to look at, not this test alone. Whether the CloudKit mirroring exports such a row again cannot be
/// measured without CloudKit; the row is in the save, so the persistent history names it.
struct ArchiveImportLinkMeasurement {
    static let metadataTables = ["ZTAG", "ZCORRESPONDENT", "ZDOCUMENTTYPE"]

    struct Measured {
        /// The entity names of the records in `changedModelsArray` that the context did not insert.
        var changedExisting: Set<String> = []
        /// The `UPDATE` statements of the save that name a metadata table.
        var metadataUpdates: [String] = []
    }

    static func entity(of model: any PersistentModel) -> String? {
        switch model {
        case is DokumentumCore.Tag: "Tag"
        case is Correspondent: "Correspondent"
        case is DocumentType: "DocumentType"
        default: nil
        }
    }

    /// Seeds one tag, correspondent and type, then in a fresh context makes `change` and saves, recording the SQL.
    static func measure(
        _ change: (ModelContext, DokumentumCore.Tag, Correspondent, DocumentType) -> Void
    ) async throws -> Measured {
        let store = try TemporaryStore()
        defer { store.remove() }
        let seed = ModelContext(store.container)
        seed.insert(DokumentumCore.Tag(name: "Haus"))
        seed.insert(Correspondent(name: "Stadtwerke"))
        seed.insert(DocumentType(name: "Rechnung"))
        try seed.save()

        let context = ModelContext(store.container)
        context.autosaveEnabled = false
        let tag = try #require(try context.fetch(FetchDescriptor<DokumentumCore.Tag>()).first)
        let correspondent = try #require(try context.fetch(FetchDescriptor<Correspondent>()).first)
        let type = try #require(try context.fetch(FetchDescriptor<DocumentType>()).first)
        change(context, tag, correspondent, type)
        var measured = Measured()
        let inserted = Set(context.insertedModelsArray.map(\.persistentModelID))
        measured.changedExisting = Set(
            context.changedModelsArray.filter { !inserted.contains($0.persistentModelID) }.compactMap(entity(of:)))
        let recording = try SQLLog.Recording()
        try context.save()
        measured.metadataUpdates = try await recording.statements().filter { statement in
            statement.hasPrefix("UPDATE") && metadataTables.contains { SQLLog.statement(statement, names: $0) }
        }
        return measured
    }

    /// `UPDATE … SET Z_OPT = ? WHERE Z_PK = ? AND Z_OPT = ?`: no column but the row's version.
    static func writesTheVersionOnly(_ statement: String) -> Bool {
        let words = statement.split(separator: " ").map(String.init)
        guard let set = words.firstIndex(of: "SET"), let condition = words.firstIndex(of: "WHERE") else { return false }
        return Array(words[(set + 1)..<condition]) == ["Z_OPT", "=", "?"]
            && Array(words[(condition + 1)...]) == ["Z_PK", "=", "?", "AND", "Z_OPT", "=", "?"]
    }

    /// A new document linked to an existing correspondent, type and tag.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func linkingADocumentWritesTheMetadataRows() async throws {
        let measured = try await Self.measure { context, tag, correspondent, type in
            let document = Document(title: "Brief")
            context.insert(document)
            document.correspondent = correspondent
            document.documentType = type
            document.tags = [tag]
        }
        #expect(measured.changedExisting == ["Tag", "Correspondent", "DocumentType"], "\(measured)")
        for table in Self.metadataTables {
            #expect(
                measured.metadataUpdates.contains { SQLLog.statement($0, names: table) },
                "no UPDATE of \(table): \(measured.metadataUpdates)")
        }
        #expect(measured.metadataUpdates.count == 3)
        #expect(measured.metadataUpdates.allSatisfy(Self.writesTheVersionOnly), "\(measured.metadataUpdates)")
    }

    /// A new tag whose parent is an existing tag.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func aNewChildWritesItsParentsRow() async throws {
        let measured = try await Self.measure { context, tag, _, _ in
            let child = DokumentumCore.Tag(name: "Garten")
            context.insert(child)
            child.parent = tag
        }
        #expect(measured.changedExisting == ["Tag"], "\(measured)")
        #expect(measured.metadataUpdates.contains { SQLLog.statement($0, names: "ZTAG") }, "\(measured)")
        #expect(measured.metadataUpdates.count == 1)
        #expect(measured.metadataUpdates.allSatisfy(Self.writesTheVersionOnly), "\(measured.metadataUpdates)")
    }
}
