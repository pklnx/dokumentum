import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The importer never writes the copy-order token (pklnx/dokumentum-legacy#335, schema V5): every import makes a fresh one, so two devices
/// that import one folder get copies that are equal in `id`, `instanceID`, `createdAt` and `modifiedAt` and differ in
/// the token. It builds its rows with the models' own `init`s, which assign it.
struct ArchiveImporterTokenTests {
    typealias I = ArchiveImportFixtures

    /// Every row of the five entities with a token, by entity and `instanceID`: its `id`, its dates and its token.
    private struct Row: Equatable {
        var id: UUID
        var createdAt: Date
        var modifiedAt: Date?
        var tiebreaker: UUID?
    }

    private static func rows(_ container: ModelContainer) throws -> [String: Row] {
        let context = ModelContext(container)
        var rows: [String: Row] = [:]
        for row in try context.fetch(FetchDescriptor<Document>()) {
            rows["Document \(row.instanceID)"] = Row(
                id: row.id, createdAt: row.createdAt, modifiedAt: row.modifiedAt, tiebreaker: row.tiebreaker)
        }
        for row in try context.fetch(FetchDescriptor<DokumentumCore.Tag>()) {
            rows["Tag \(row.instanceID)"] = Row(
                id: row.id, createdAt: row.createdAt, modifiedAt: nil, tiebreaker: row.tiebreaker)
        }
        for row in try context.fetch(FetchDescriptor<Correspondent>()) {
            rows["Correspondent \(row.instanceID)"] = Row(
                id: row.id, createdAt: row.createdAt, modifiedAt: nil, tiebreaker: row.tiebreaker)
        }
        for row in try context.fetch(FetchDescriptor<DocumentType>()) {
            rows["DocumentType \(row.instanceID)"] = Row(
                id: row.id, createdAt: row.createdAt, modifiedAt: nil, tiebreaker: row.tiebreaker)
        }
        for row in try context.fetch(FetchDescriptor<SavedView>()) {
            rows["SavedView \(row.instanceID)"] = Row(
                id: row.id, createdAt: row.createdAt, modifiedAt: nil, tiebreaker: row.tiebreaker)
        }
        return rows
    }

    /// One folder imported into two stores: the documents (live and trashed), tags, the correspondent, the type and
    /// the saved view are equal in `id`, `instanceID`, `createdAt` and `modifiedAt`, and their tokens all exist and
    /// all differ.
    @Test func oneFolderImportedTwiceGivesCopiesThatDifferOnlyInTheToken() async throws {
        let source = try TestSupport.makeContainer()
        try ArchiveGoldenTests.seed(source)
        let archive = try await I.archive(of: source)

        let first = try TestSupport.makeContainer()
        let second = try TestSupport.makeContainer()
        try await I.importing(archive, into: first)
        try await I.importing(archive, into: second)

        let (left, right) = (try Self.rows(first), try Self.rows(second))
        // Two documents, two tags, one correspondent, one type, one saved view.
        #expect(left.count == 7, "\(left.keys.sorted())")
        #expect(Set(left.keys) == Set(right.keys))
        for key in left.keys.sorted() {
            let (a, b) = (try #require(left[key]), try #require(right[key]))
            #expect(a.id == b.id, "\(key)")
            #expect(a.createdAt == b.createdAt, "\(key)")
            #expect(a.modifiedAt == b.modifiedAt, "\(key)")
            #expect(a.tiebreaker != nil && b.tiebreaker != nil, "\(key): the import gives a token")
            #expect(a.tiebreaker != b.tiebreaker, "\(key): the token differs between the two imports")
        }
        #expect(left.keys.contains { $0.hasPrefix("SavedView ") })
        #expect(Set(left.values.compactMap { $0.tiebreaker }).count == 7, "no token is shared inside one store either")
    }
}
