import DokumentumCore
import DokumentumCoreTestSupport
import Foundation
import SwiftData
import Testing

/// The purge and V4's document fields (pklnx/dokumentum-legacy#14, part 1; Revision 1, R1.1). The purge compares its plan-time row with a row
/// captured at the re-check (`RowState.DocumentRow`), so both must hold `notes`, `isFavorite` and `archiveSerialNumber`
/// with their values: a document that has them set is still purged, and a change of one of them alone in the re-check
/// window makes the purge skip the document. The changes are saved **without `touch()`**, so `modifiedAt` stays and
/// only the field's own comparison can cause the skip.
///
/// Counter-proofs (PR pklnx/dokumentum-legacy#249): the plan-time row built with the three fields at `""`, `false` and `0` (the first test
/// fails: the document is never purged); the re-check's comparison without `archiveSerialNumber` (its case of the
/// second test fails).
@MainActor
struct TrashPurgeV4FieldsTests {
    /// A trashed document with a note, a favorite flag and ASN 7, first seen at `purgeStart`, so due at `purgeDue`.
    static func insertWithEveryV4Field(into store: PurgeStore) throws -> PersistentIdentifier {
        let id = try store.insert(deletedAt: purgeStart)
        try store.write(id) { document in
            document.notes = "Gekündigt zum **31. März**."
            document.isFavorite = true
            document.archiveSerialNumber = 7
            document.touch(purgeStart)
        }
        try store.see(at: purgeStart)
        return id
    }

    @Test func aDueDocumentWithANoteAFavoriteAndAnASNIsPurged() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try Self.insertWithEveryV4Field(into: store)

        let report = try store.perform()
        #expect(report.due == 1, "\(report)")
        #expect(report.deleted == 1, "\(report)")
        #expect(report.skippedAsChanged == 0, "\(report)")
        #expect(try store.documents()[id] == nil)
        #expect(try store.blobCounts() == [0, 0, 0])
    }

    enum Field: String, CaseIterable, Sendable {
        case notes, isFavorite, archiveSerialNumber
    }

    /// One field changed alone at `beforeRecheck`, without `touch()`: skipped in this run, counted as skipped, and
    /// purged in the next run, which plans again with the new value.
    @Test(arguments: Field.allCases)
    func oneFieldChangedInTheWindowIsSkippedThenPurged(_ field: Field) throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try Self.insertWithEveryV4Field(into: store)
        let modifiedAt = try #require(try ModelContext(store.container).fetch(FetchDescriptor<Document>()).first)
            .modifiedAt

        let report = try store.perform(
            hooks: TrashPurge.Hooks(beforeRecheck: { _ in
                do {
                    try store.write(id) { document in
                        switch field {
                        case .notes: document.notes = "Doch nicht gekündigt."
                        case .isFavorite: document.isFavorite = false
                        case .archiveSerialNumber: document.archiveSerialNumber = 8
                        }
                    }
                } catch {
                    Issue.record("the write was not saved: \(error)")
                }
            }))
        #expect(report.due == 1, "\(field.rawValue): \(report)")
        #expect(report.deleted == 0, "\(field.rawValue): \(report)")
        #expect(report.skippedAsChanged == 1, "\(field.rawValue): \(report)")
        let kept = try #require(
            try ModelContext(store.container).fetch(FetchDescriptor<Document>()).first,
            "\(field.rawValue): the document is gone")
        #expect(kept.modifiedAt == modifiedAt, "\(field.rawValue): the write did not touch")
        #expect(kept.deletedAt != nil)

        let next = try store.perform()
        #expect(next.deleted == 1, "\(field.rawValue): \(next)")
        #expect(next.skippedAsChanged == 0, "\(field.rawValue): \(next)")
        #expect(try store.documents()[id] == nil)
    }
}
