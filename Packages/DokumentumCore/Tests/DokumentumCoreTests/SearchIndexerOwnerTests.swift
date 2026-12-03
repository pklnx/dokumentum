import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// The search index's owner of a text (pklnx/dokumentum-legacy#344, part 1b-R of #32; test 7, review B2): of copies sharing an `instanceID`
/// the index holds the text of the pick among the copies that link a text, and it decides again, by a light read that
/// reads no text row, when a `Document` update lists `modifiedAt` or `tiebreaker` and when the owning text row is
/// deleted (the text alone, or with its `Document` in a purge).
@MainActor
struct SearchIndexerOwnerTests {
    nonisolated static let start = processingStart

    /// A copy of one document with a text of its own, and no file (the search reads no PDF).
    nonisolated static func copy(_ title: String, token: Int?, modifiedAt: TimeInterval, text: String) -> CopySpec {
        CopySpec(title, token: token.map(copyToken), modifiedAt: start.addingTimeInterval(modifiedAt)).with {
            $0.file = false
            $0.extractedText = text
        }
    }

    /// An indexer that is built and ready, with the reads it makes counted.
    @MainActor
    struct Running {
        let indexer: SearchIndexer
        let recorder: StateRecorder
        let spy: OwnerReadSpy

        func stop() {
            recorder.cancel()
            indexer.stop()
        }
    }

    static func run(on container: ModelContainer, spy: OwnerReadSpy = OwnerReadSpy()) async throws -> Running {
        let indexer = SearchIndexer(container: container, hooks: spy.hooks())
        let recorder = StateRecorder(indexer.updates())
        indexer.start()
        await recorder.ready.wait()
        return Running(indexer: indexer, recorder: recorder, spy: spy)
    }

    /// A fresh index on the same store: what a rebuild at the next launch holds.
    static func rebuilt(_ container: ModelContainer) async throws -> SearchIndexer {
        let fresh = SearchIndexer(container: container)
        let recorder = StateRecorder(fresh.updates())
        defer { recorder.cancel() }
        fresh.start()
        await recorder.ready.wait()
        fresh.stop()
        return fresh
    }

    // MARK: The owner follows the pick

    /// Build with two copies, each with a text. Edit the copy that is not the owner so that it becomes the pick (an edit
    /// with no text change): the index then holds that copy's text, equal to a fresh rebuild, and the stored key is the
    /// new `modifiedAt`. *Counter-proof:* leaving `textChange` as it was (no re-decide) fails the first search.
    @Test(arguments: SearchIndexerTests.Store.allCases)
    func editingTheOtherCopyMakesItTheOwner(store: SearchIndexerTests.Store) async throws {
        let container = try SearchIndexerTests.container(store)
        let id = try TestSupport.insertCopies(
            [
                Self.copy("A", token: 1, modifiedAt: 10, text: "alphawort"),
                Self.copy("B", token: 2, modifiedAt: 0, text: "betawort"),
            ], into: container)
        let running = try await Self.run(on: container)
        defer { running.stop() }
        #expect(await running.indexer.search("alphawort").matches == [id])
        #expect(await running.indexer.search("betawort").matches == [])
        #expect(await running.indexer.ownerKey(of: id)?.modifiedAt == Self.start.addingTimeInterval(10))

        let later = Self.start.addingTimeInterval(20)
        try TestSupport.edit("B", of: id, in: container) { document, _ in document.modifiedAt = later }
        await running.recorder.ready.wait(for: 2)

        #expect(await running.indexer.search("betawort").matches == [id], "the copy that is the pick now")
        #expect(await running.indexer.search("alphawort").matches == [])
        let key = try #require(await running.indexer.ownerKey(of: id))
        #expect(key.modifiedAt == later && key.tiebreaker == copyToken(2), "the stored key is the new one")
        let fresh = try await Self.rebuilt(container)
        #expect(await fresh.search("betawort").matches == [id])
        #expect(await fresh.search("alphawort").matches == [])
        #expect(await fresh.statistics == running.indexer.statistics, "equal to a rebuild")
    }

    /// The edit of the owner itself (it stays the pick, its `modifiedAt` moves on) refreshes the stored key only.
    @Test func editingTheOwnerRefreshesTheKeyAndReadsNoText() async throws {
        let container = try TestSupport.makeContainer()
        let id = try TestSupport.insertCopies(
            [
                Self.copy("A", token: 1, modifiedAt: 10, text: "alphawort"),
                Self.copy("B", token: 2, modifiedAt: 0, text: "betawort"),
            ], into: container)
        let running = try await Self.run(on: container)
        defer { running.stop() }
        let before = running.spy.textReads

        let later = Self.start.addingTimeInterval(30)
        try TestSupport.edit("A", of: id, in: container) { document, _ in document.modifiedAt = later }
        await running.recorder.ready.wait(for: 2)

        #expect(await running.indexer.search("alphawort").matches == [id])
        #expect(await running.indexer.ownerKey(of: id)?.modifiedAt == later)
        #expect(running.spy.ownerReads >= 1, "the owner was decided again")
        #expect(running.spy.textReads == before, "and no text row was read")
    }

    /// An edit of a document **without copies** reads no text row either (the light read finds the owner that stands).
    /// *Counter-proof:* upserting again on every `modifiedAt` change (`.documentLink` for it) reads the text row.
    @Test func anEditWithoutCopiesReadsNoTextRow() async throws {
        let container = try TestSupport.makeContainer()
        let id = try SearchStore.insert(title: "Einzeln", text: "einzelwort", in: container)
        let running = try await Self.run(on: container)
        defer { running.stop() }
        let before = running.spy.textReads

        try SearchStore.edit(id, in: container) { $0.modifiedAt = Self.start.addingTimeInterval(5) }
        await running.recorder.ready.wait(for: 2)

        #expect(await running.indexer.search("einzelwort").matches == [id])
        #expect(running.spy.ownerReads >= 1, "the light read ran")
        #expect(running.spy.textReads == before, "no text row was read")
    }

    // MARK: Clock skew, deleted owner, repair merge

    /// The owner's `modifiedAt` drops **below** the other copy's (clock skew). After 1b-W the four writers cannot produce
    /// it, so the test saves it directly, as a remote or an older build's write would. The owner moves. *Counter-proof:*
    /// re-upserting only the changed copy's text leaves the owner where it was.
    @Test func theOwnerMovesWhenItsModifiedAtDropsBelowTheOtherCopys() async throws {
        let container = try TestSupport.makeContainer()
        let id = try TestSupport.insertCopies(
            [
                Self.copy("A", token: 1, modifiedAt: 100, text: "alphawort"),
                Self.copy("B", token: 2, modifiedAt: 50, text: "betawort"),
            ], into: container)
        let running = try await Self.run(on: container)
        defer { running.stop() }
        #expect(await running.indexer.search("alphawort").matches == [id])

        try TestSupport.edit("A", of: id, in: container) { document, _ in
            document.modifiedAt = Self.start.addingTimeInterval(10)
        }
        await running.recorder.ready.wait(for: 2)

        #expect(await running.indexer.search("betawort").matches == [id])
        #expect(await running.indexer.search("alphawort").matches == [])
        let fresh = try await Self.rebuilt(container)
        #expect(await fresh.statistics == running.indexer.statistics)
    }

    /// A deleted owner: the owner's text row is deleted, and the other copy's text is indexed at once, equal to a
    /// rebuild (the gap N6 closed). *Counter-proof:* no re-decide on a delete leaves the index without text.
    @Test func theOtherCopysTextIsIndexedWhenTheOwnersTextIsDeleted() async throws {
        let container = try TestSupport.makeContainer()
        let id = try TestSupport.insertCopies(
            [
                Self.copy("A", token: 1, modifiedAt: 10, text: "alphawort"),
                Self.copy("B", token: 2, modifiedAt: 0, text: "betawort"),
            ], into: container)
        let running = try await Self.run(on: container)
        defer { running.stop() }
        #expect(await running.indexer.search("alphawort").matches == [id])

        let context = ModelContext(container)
        let owner = try #require(
            try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.title == "A" })).first)
        context.delete(try #require(owner.text))
        try context.save()
        await running.recorder.ready.wait(for: 2)

        #expect(await running.indexer.search("betawort").matches == [id], "indexed at once, not at the next launch")
        #expect(await running.indexer.search("alphawort").matches == [])
        let fresh = try await Self.rebuilt(container)
        #expect(await fresh.search("betawort").matches == [id])
        #expect(await fresh.statistics == running.indexer.statistics)
    }

    /// The plan's case of the deleted owner: the **purge deletes the owning `Document`** (a trashed pick whose expiry has
    /// passed; its text goes by the cascade), and the other copy, live, has its text indexed at once, equal to a rebuild.
    /// *Counter-proof:* no re-decision on a deleted owning text leaves the index without the other copy's text.
    @Test func thePurgeOfTheOwningDocumentIndexesTheOtherCopysTextAtOnce() async throws {
        let container = try TestSupport.makeContainer()
        let trashedAt = Self.start
        let id = try TestSupport.insertCopies(
            [
                Self.copy("A", token: 1, modifiedAt: 10, text: "alphawort").with { $0.deletedAt = trashedAt },
                Self.copy("B", token: 2, modifiedAt: 0, text: "betawort"),
            ], into: container)
        let running = try await Self.run(on: container)
        defer { running.stop() }
        #expect(await running.indexer.ownerKey(of: id)?.tiebreaker == copyToken(1), "the trashed pick owns the text")

        let suite = TestDefaultsSuite(topic: "TrashSightings")
        defer { suite.remove() }
        let sightings = TrashSightings(defaultsSuite: suite.name)
        sightings.replace(with: [TrashSighting.Key(instanceID: id, deletedAt: trashedAt): trashedAt])
        let report = try TrashPurge.perform(
            in: container, now: trashedAt.addingTimeInterval(40 * 86_400), mode: .noGate, lastImportStart: nil,
            retention: .standard, sightings: sightings)
        #expect(report.deleted == 1)
        await running.recorder.ready.wait(for: 2)

        let titles = try ModelContext(container).fetch(FetchDescriptor<Document>()).map(\.title)
        #expect(titles == ["B"], "the owning Document is gone, the other copy stays")
        #expect(await running.indexer.search("betawort").matches == [id], "indexed at once, not at the next launch")
        #expect(await running.indexer.search("alphawort").matches == [])
        #expect(await running.indexer.ownerKey(of: id)?.tiebreaker == copyToken(2))
        let fresh = try await Self.rebuilt(container)
        #expect(await fresh.search("betawort").matches == [id])
        #expect(await fresh.statistics == running.indexer.statistics, "equal to a rebuild")
    }

    /// A repair merge touches every document of the loser: 300 documents without copies, one save. The light read runs
    /// in one group, and no text row is read. *Counter-proof:* re-upserting on every `modifiedAt` change reads 300 texts.
    @Test func aMergeThatTouchesThreeHundredDocumentsReadsNoTextRow() async throws {
        let container = try TestSupport.makeContainer()
        var ids: [UUID] = []
        for number in 0..<300 {
            ids.append(try SearchStore.insert(title: "Akte \(number)", text: "wort\(number)", in: container))
        }
        let running = try await Self.run(on: container)
        defer { running.stop() }
        let before = running.spy.textReads
        let readsBefore = running.spy.ownerReads

        let context = ModelContext(container)
        for document in try context.fetch(FetchDescriptor<Document>()) {
            document.modifiedAt = Self.start.addingTimeInterval(60)
        }
        try context.save()
        await running.recorder.ready.wait(for: 2)

        #expect(running.spy.textReads == before, "no text row was read")
        #expect(running.spy.ownerReads - readsBefore == 1, "one light read for the 300 documents")
        #expect(await running.indexer.search("wort299").matches == [ids[299]])
    }

    // MARK: Ties, retry

    /// Among copies equal in the pick's key (legacy rows without tokens) the index has no fetch order, so the **owner
    /// stays**: the light read puts it first. Named in `search.md`.
    @Test func theExistingOwnerWinsALegacyTie() throws {
        let container = try TestSupport.makeContainer()
        let id = try TestSupport.insertCopies(
            [
                Self.copy("A", token: nil, modifiedAt: 0, text: "alphawort"),
                Self.copy("B", token: nil, modifiedAt: 0, text: "betawort"),
            ], into: container)
        let context = ModelContext(container)
        let documents = try context.fetch(FetchDescriptor<Document>())
        let texts = Dictionary(
            uniqueKeysWithValues: documents.compactMap { document in
                document.text.map { (document.title, $0.persistentModelID) }
            })

        for owner in ["A", "B"] {
            let choices = try SearchStoreReader.ownerChoices(
                ofDocuments: [], instances: [id], owners: [id: try #require(texts[owner])], in: ModelContext(container))
            #expect(choices.map(\.text) == [texts[owner]], "the owner \(owner) stays")
        }
    }

    /// A failed light read goes into the retry set and is read again with the next history read: the owner moves then.
    @Test func aFailedOwnerReadIsReadAgainOnTheNextEvent() async throws {
        let container = try TestSupport.makeContainer()
        let id = try TestSupport.insertCopies(
            [
                Self.copy("A", token: 1, modifiedAt: 10, text: "alphawort"),
                Self.copy("B", token: 2, modifiedAt: 0, text: "betawort"),
            ], into: container)
        let spy = OwnerReadSpy()
        let running = try await Self.run(on: container, spy: spy)
        defer { running.stop() }

        spy.failOwnerReads(true)
        try TestSupport.edit("B", of: id, in: container) { document, _ in
            document.modifiedAt = Self.start.addingTimeInterval(20)
        }
        await running.recorder.ready.wait(for: 2)
        #expect(await running.indexer.search("alphawort").matches == [id], "a failed read keeps what is indexed")

        spy.failOwnerReads(false)
        try SearchStore.edit(id, in: container) { $0.notes = "Notiz" }
        await running.recorder.ready.wait(for: 3)
        #expect(await running.indexer.search("betawort").matches == [id])
        #expect(await running.indexer.search("alphawort").matches == [])
    }
}

/// Counts the reads of text rows and of owners, and fails the owner reads on request.
final class OwnerReadSpy: Sendable {
    private struct State {
        var textReads = 0
        var ownerReads = 0
        var failing = false
    }

    struct Failed: Error {}

    private let state = Mutex(State())

    var textReads: Int { state.withLock { $0.textReads } }
    var ownerReads: Int { state.withLock { $0.ownerReads } }

    func failOwnerReads(_ failing: Bool) { state.withLock { $0.failing = failing } }

    func hooks() -> SearchIndexer.Hooks {
        var hooks = SearchIndexer.Hooks()
        hooks.readTexts = { [self] ids, context in
            state.withLock { $0.textReads += 1 }
            return try SearchStoreReader.texts(ids, in: context)
        }
        hooks.readOwners = { [self] documents, instances, owners, context in
            let fails = state.withLock { state in
                state.ownerReads += 1
                return state.failing
            }
            if fails { throw Failed() }
            return try SearchStoreReader.ownerChoices(
                ofDocuments: documents, instances: instances, owners: owners, in: context)
        }
        return hooks
    }
}
