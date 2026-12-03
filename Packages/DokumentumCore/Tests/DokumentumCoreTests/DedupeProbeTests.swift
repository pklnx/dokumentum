import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The probes N10 (a) to (c) of plan rev 4 on #38, with the results posted on pklnx/dokumentum-legacy#362 asserted (#32, part 3b). K and L
/// share an `id`; each has a file, a thumbnail and a text. K has tag t1; L has t1 and t2; both have one correspondent
/// and one type. What a document delete writes is what pass 6's applier is built on.
struct DedupeProbeTests {
    private static func seed(_ store: DedupeStoreFixture, bytes: Int = 3_000) throws -> (
        keeper: PersistentIdentifier, loser: PersistentIdentifier
    ) {
        let base = DedupeSpec("K", token: 1).with {
            $0.correspondent = "Stadtwerke"
            $0.documentType = "Rechnung"
            $0.pdf = Data(repeating: 7, count: bytes)
        }
        let keys = try store.insert([
            base.with { $0.tags = ["t1"] },
            base.with {
                $0.name = "L"
                $0.token = 2
                $0.tags = ["t1", "t2"]
            },
        ])
        return (try #require(keys["K"]), try #require(keys["L"]))
    }

    private static func document(_ id: PersistentIdentifier, in context: ModelContext, blobs: Bool) throws -> Document {
        var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.persistentModelID == id })
        descriptor.fetchLimit = 1
        descriptor.relationshipKeyPathsForPrefetching =
            blobs
            ? [\.correspondent, \.documentType, \.tags, \.file, \.thumbnail, \.text]
            : [\.correspondent, \.documentType, \.tags]
        return try #require(try context.fetch(descriptor).first)
    }

    /// The `didSave` of the next save of a context of `container`, by kind of change, as entity names.
    private final class SaveRecorder: @unchecked Sendable {
        let changes = MutexBox<[String: [String]]>([:])
        // Written once, in `init`, and only read afterwards.
        private var token: (any NSObjectProtocol)?

        /// Records the saves of contexts of `container` only: other tests save in parallel.
        init(_ container: ModelContainer) {
            let changes = changes
            let observed = ObjectIdentifier(container)
            token = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) {
                notification in
                guard let context = notification.object as? ModelContext,
                    ObjectIdentifier(context.container) == observed
                else { return }
                var found: [String: [String]] = [:]
                for key in [
                    ModelContext.NotificationKey.insertedIdentifiers, .updatedIdentifiers, .deletedIdentifiers,
                ] {
                    let ids = notification.userInfo?[key.rawValue] as? [PersistentIdentifier] ?? []
                    found[key.rawValue] = ids.map(\.entityName).sorted()
                }
                changes.mutate { $0 = found }
            }
        }

        func stop() {
            if let token { NotificationCenter.default.removeObserver(token) }
        }

        func names(_ key: ModelContext.NotificationKey) -> [String] { changes.value[key.rawValue] ?? [] }
    }

    /// (a) Deleting L: before the save no row is changed or inserted, and the deleted rows are L, its file, thumbnail
    /// and text (whether its relationships were read first or not). The inverse rows show only in `didSave`: the
    /// correspondent, the type and both tags are updated. K is not written; every inverse record's row state is as
    /// before (D3 holds with them: their `documents` side is no field of a row state).
    @Test(arguments: [false, true])
    func aDeleteWritesTheLosersRowsAndTheInverseRowsOnly(readRelationshipsFirst: Bool) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let (keeper, loser) = try Self.seed(store)
        let states = try store.states()
        let inverseBefore = try Self.inverseStates(store)

        let context = ModelContext(store.container)
        context.autosaveEnabled = false
        let document = try Self.document(loser, in: context, blobs: readRelationshipsFirst)
        context.delete(document)
        #expect(context.changedModelsArray.isEmpty)
        #expect(context.insertedModelsArray.isEmpty)
        let deleted = context.deletedModelsArray.map(\.persistentModelID.entityName).sorted()
        #expect(deleted == ["Document", "DocumentFile", "DocumentText", "DocumentThumbnail"])

        let recorder = SaveRecorder(store.container)
        defer { recorder.stop() }
        try context.save()
        #expect(recorder.names(.updatedIdentifiers) == ["Correspondent", "DocumentType", "Tag", "Tag"])
        #expect(
            recorder.names(.deletedIdentifiers) == ["Document", "DocumentFile", "DocumentText", "DocumentThumbnail"])
        #expect(recorder.names(.insertedIdentifiers).isEmpty)
        let keeperBefore = try #require(states[keeper])
        #expect(try store.states() == [keeper: keeperBefore], "K is not written")
        #expect(try Self.inverseStates(store) == inverseBefore)
    }

    /// (b) The cascade: after the save L's file, thumbnail and text are gone, no orphan is left, and K's three blobs are
    /// linked. The same whether the blobs were faults, read, or prefetched.
    @Test(arguments: ["faults", "read", "prefetched"])
    func theCascadeTakesTheLosersBlobs(blobs: String) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let (keeper, loser) = try Self.seed(store)
        let context = ModelContext(store.container)
        let document = try Self.document(loser, in: context, blobs: blobs == "prefetched")
        if blobs == "read" {
            _ = document.file?.pdfData?.count
            _ = document.thumbnail?.imageData?.count
            _ = document.text?.extractedText
        }
        context.delete(document)
        try context.save()

        #expect(try store.blobCounts() == [1, 1, 1], "no orphan")
        let fresh = try Self.document(keeper, in: ModelContext(store.container), blobs: true)
        #expect(fresh.file != nil && fresh.thumbnail != nil && fresh.text != nil)
    }

    /// The two sizes of the probes (first review of pklnx/dokumentum-legacy#380, B1): 3,000 bytes are stored inline in the database row; 2.1 MB
    /// lie above SwiftData's external-storage threshold and are stored as a file of their own.
    static let sizes = [3_000, 2_100_000]

    /// (c) Context 2 deletes K (the purge) while context 1 holds K with its file prefetched. Context 1 deletes L and saves,
    /// with no trap and no error, at either size. What context 1 can still read of K's data depends on the size: an inline
    /// PDF reads stale (all its bytes); a PDF in external storage is gone with its file, and reading it raises an uncaught
    /// `NSInternalInconsistencyException`, "External data reference can't find underlying file", which ends the process
    /// (`theDataOfADeletedExternalFileCannotBeRead`, not run by default). So the applier never reads a keeper's data in
    /// the delete context, and the last check before the save is the only guard against a purge of the keeper. (Without
    /// the prefetch, even reading the file record of a deleted K traps, "backing data could no longer be found".)
    @Test(arguments: Self.sizes)
    func aPurgeOfTheKeeperInTheWindowGivesNoTrapAtTheSave(bytes: Int) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let (keeper, loser) = try Self.seed(store, bytes: bytes)
        let first = ModelContext(store.container)
        first.autosaveEnabled = false
        let heldKeeper = try Self.document(keeper, in: first, blobs: true)
        let heldLoser = try Self.document(loser, in: first, blobs: true)

        let second = ModelContext(store.container)
        second.delete(try Self.document(keeper, in: second, blobs: true))
        try second.save()

        if bytes < 100_000 {
            #expect(heldKeeper.file?.pdfData?.count == bytes, "inline: stale bytes")
        }
        first.delete(heldLoser)
        try first.save()
        #expect(try store.keys().isEmpty)
        #expect(try store.blobCounts() == [0, 0, 0])
    }

    /// The crash of (c) with a PDF in external storage, run by hand: `DOKUMENTUM_PROBE_EXTERNAL_CRASH=1 swift test
    /// --filter theDataOfADeletedExternalFileCannotBeRead` ends the process with "*** Terminating app due to uncaught
    /// exception 'NSInternalInconsistencyException', reason: 'External data reference can't find underlying file.'"
    /// (measured 2026-11-22 for pklnx/dokumentum-legacy#380). It cannot be asserted in-process: Swift does not catch the exception.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DOKUMENTUM_PROBE_EXTERNAL_CRASH"] == "1"))
    func theDataOfADeletedExternalFileCannotBeRead() throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let (keeper, _) = try Self.seed(store, bytes: 2_100_000)
        let first = ModelContext(store.container)
        let heldKeeper = try Self.document(keeper, in: first, blobs: true)
        let second = ModelContext(store.container)
        second.delete(try Self.document(keeper, in: second, blobs: true))
        try second.save()
        _ = heldKeeper.file?.pdfData?.count
        Issue.record("the read returned")
    }

    /// N1: two contexts delete the same L, both with its blobs prefetched: both saves return, and L is deleted once, at
    /// either size. (Without the prefetch, the second save traps with the same message; `DedupeApplierTests` runs the
    /// applier.)
    @Test(arguments: Self.sizes)
    func twoDeletesOfOneLoserWithItsBlobsLoadedBothSave(bytes: Int) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let (keeper, loser) = try Self.seed(store, bytes: bytes)
        let first = ModelContext(store.container)
        first.autosaveEnabled = false
        let held = try Self.document(loser, in: first, blobs: true)

        let second = ModelContext(store.container)
        second.delete(try Self.document(loser, in: second, blobs: true))
        try second.save()
        first.delete(held)
        try first.save()

        #expect(try store.keys() == [keeper])
        #expect(try store.blobCounts() == [1, 1, 1])
    }

    /// The row states of every correspondent, type and tag.
    private static func inverseStates(_ store: DedupeStoreFixture) throws -> [UUID: RowState] {
        let context = ModelContext(store.container)
        var states: [UUID: RowState] = [:]
        for record in try context.fetch(FetchDescriptor<Correspondent>()) {
            states[record.instanceID] = RowState.capture(record)
        }
        for record in try context.fetch(FetchDescriptor<DocumentType>()) {
            states[record.instanceID] = RowState.capture(record)
        }
        for record in try context.fetch(FetchDescriptor<DokumentumCore.Tag>()) {
            states[record.instanceID] = RowState.capture(record)
        }
        return states
    }
}
