import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData
import Testing

/// Empty Trash against a competing save (pklnx/dokumentum-legacy#247): another context deletes or restores a confirmed document inside
/// `emptyTrash`, through its seams (`DocumentTrash.Hooks`). On a store on disk with blobs, as the purge's race tests
/// (`PurgeStore`).
@MainActor
struct DocumentTrashRaceTests {
    /// Where the competing save runs.
    enum Window: String, CaseIterable, Sendable {
        /// After the read, before the delete context fetches the documents.
        case beforeDeleteFetch
        /// After the delete, before the save.
        case beforeSave
    }

    /// The competing delete of the same document and its blobs.
    enum Competitor: String, CaseIterable, Sendable {
        /// The other device's purge or Empty Trash arriving by import: the document, its file, thumbnail and text,
        /// each deleted in a context of its own and saved once.
        case importedDelete
        /// A second Empty Trash on this device (another window).
        case secondEmptyTrash
    }

    /// Runs `body` the first time the hook is called; a failure is recorded.
    private final class Once {
        private(set) var ran = false
        private let body: () throws -> Void

        init(_ body: @escaping () throws -> Void) {
            self.body = body
        }

        func callAsFunction(_ ids: [PersistentIdentifier]) {
            guard !ran else { return }
            ran = true
            do {
                try body()
            } catch {
                Issue.record("the competing save failed: \(error)")
            }
        }
    }

    private static func instanceID(_ id: PersistentIdentifier, in store: PurgeStore) throws -> UUID {
        try #require(try store.documents()[id]?.instanceID)
    }

    /// Deletes the document `id` with its file, thumbnail and text in a context of its own, one save.
    private static func deleteWithBlobs(_ id: PersistentIdentifier, in store: PurgeStore) throws {
        let context = ModelContext(store.container)
        context.autosaveEnabled = false
        var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.persistentModelID == id })
        descriptor.fetchLimit = 1
        let document = try #require(try context.fetch(descriptor).first)
        if let file = document.file { context.delete(file) }
        if let thumbnail = document.thumbnail { context.delete(thumbnail) }
        if let text = document.text { context.delete(text) }
        context.delete(document)
        try context.save()
    }

    /// Another save deletes a confirmed document and its blobs inside Empty Trash: no crash, no error, each document
    /// deleted once, the other confirmed document deleted too, the live one kept with its blobs. Counter-proof: the
    /// single-context delete of `main` (with the seams at the same points) traps at the save.
    @Test(arguments: Window.allCases, Competitor.allCases)
    func aCompetingDeleteOfTheSameDocumentDoesNotCrash(window: Window, competitor: Competitor) throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let raced = try store.insert(title: "Strom", deletedAt: purgeStart)
        let other = try store.insert(title: "Wasser", deletedAt: purgeStart)
        let live = try store.insert(title: "Gas")
        let racedInstance = try Self.instanceID(raced, in: store)
        let otherInstance = try Self.instanceID(other, in: store)
        let compete = Once {
            switch competitor {
            case .importedDelete:
                try Self.deleteWithBlobs(raced, in: store)
            case .secondEmptyTrash:
                let deleted = try DocumentTrash(context: store.container.mainContext).emptyTrash(
                    confirmed: [racedInstance])
                #expect(deleted == [racedInstance])
            }
        }
        let hooks =
            window == .beforeSave
            ? DocumentTrash.Hooks(beforeSave: { compete($0) })
            : DocumentTrash.Hooks(beforeDeleteFetch: { compete($0) })

        let deleted = try DocumentTrash(context: store.container.mainContext, hooks: hooks).emptyTrash(
            confirmed: [racedInstance, otherInstance])

        #expect(compete.ran)
        switch window {
        case .beforeDeleteFetch:
            #expect(deleted == [otherInstance], "the raced document was gone at the delete fetch")
        case .beforeSave:
            #expect(deleted == [racedInstance, otherInstance])
        }
        #expect(Set(try store.documents().keys) == [live])
        #expect(try store.blobCounts() == [1, 1, 1], "only the live document's file, thumbnail and text are left")
    }

    /// How the document is restored in the window.
    enum Restore: String, CaseIterable, Sendable {
        /// Another device's restore, imported: `deletedAt = nil` and `touch()` in a context of its own.
        case imported
        /// `DocumentTrash.restore` on the main context.
        case local
    }

    /// A document restored after the read, before the delete context fetches it, is seen by the delete context's
    /// check and stays, with its blobs; the other confirmed document is deleted. Counter-proofs: drop that check, or
    /// the single-context delete of `main` (seam after its fetch), and the restored document is deleted.
    @Test(arguments: Restore.allCases)
    func aDocumentRestoredBeforeTheDeleteFetchStays(_ restore: Restore) throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let restored = try store.insert(title: "Strom", deletedAt: purgeStart)
        let other = try store.insert(title: "Wasser", deletedAt: purgeStart)
        let restoredInstance = try Self.instanceID(restored, in: store)
        let otherInstance = try Self.instanceID(other, in: store)
        let restoredAt = purgeStart.addingTimeInterval(purgeDay)
        let write = Once {
            switch restore {
            case .imported:
                try store.write(restored) { document in
                    document.deletedAt = nil
                    document.touch(restoredAt)
                }
            case .local:
                let trash = DocumentTrash(context: store.container.mainContext, now: { restoredAt })
                #expect(try trash.restore([restoredInstance]) == [restoredInstance])
            }
        }

        let deleted = try DocumentTrash(
            context: store.container.mainContext, hooks: DocumentTrash.Hooks(beforeDeleteFetch: { write($0) })
        ).emptyTrash(confirmed: [restoredInstance, otherInstance])

        #expect(write.ran)
        #expect(deleted == [otherInstance])
        let documents = try store.documents()
        #expect(Set(documents.keys) == [restored])
        #expect(documents[restored]?.trashed == false)
        #expect(try store.blobCounts() == [1, 1, 1], "the restored document keeps its file, thumbnail and text")
    }

    /// The residual: a restore saved by another context between the delete and the save is lost, the document is
    /// deleted (as in the purge, `TrashPurgeRaceTests`). Pinned so a change to it is seen.
    @Test func aRestoreSavedBetweenTheDeleteAndTheSaveIsLost() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try store.insert(title: "Strom", deletedAt: purgeStart)
        let instance = try Self.instanceID(id, in: store)
        let write = Once {
            try store.write(id) { document in
                document.deletedAt = nil
                document.touch(purgeStart.addingTimeInterval(purgeDay))
            }
        }

        let deleted = try DocumentTrash(
            context: store.container.mainContext, hooks: DocumentTrash.Hooks(beforeSave: { write($0) })
        ).emptyTrash(confirmed: [instance])

        #expect(write.ran)
        #expect(deleted == [instance])
        #expect(try store.documents().isEmpty)
        #expect(try store.blobCounts() == [0, 0, 0])
    }
}
