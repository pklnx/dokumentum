import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// How the backup import writes (pklnx/dokumentum-legacy#268, part 1; plan, Revision 3, "Not atomic, resumable by repetition" and "What
/// unchanged covers"): whole units per save, a kill and a repetition, a repair run in between, an edit or a delete
/// of a used record that another context saves between the importer's read and its save, the end of the retry, a
/// store that changes after the check, cancellation, an error, and what follows the saves. Stores are on disk where a store is opened again or its rows are written by two contexts.
///
/// **A kill** is a seam that throws: the importer does nothing after it (no rollback, no cleanup), which is what a
/// process that ended there leaves in the store file; the test then opens the file with a new container.
struct ArchiveImporterWritingTests {
    typealias F = ArchiveImportFixtures
    typealias P = ArchiveImporterTests

    struct Killed: Error {}

    /// A tree of tags, a correspondent, and five documents with a file and a text each.
    static let archive = RepairSnapshot(
        documents: (1...5).map { document($0, correspondent: 10, tags: [30 + $0 % 3]) },
        metadata: [
            correspondent(10, "Telekom"), tag(30, "Haus"), tag(31, "Strom", parent: 30), tag(32, "2026", parent: 31),
            tag(33, "Alt", mergedInto: 30),
        ],
        blobs: (1...5).flatMap {
            [blob(.file, 40 + $0, documentID: $0, linkedTo: $0), blob(.text, 50 + $0, documentID: $0, linkedTo: $0)]
        })

    /// The store's records without the thumbnails, whose identities are fresh in every import.
    static func comparable(_ container: ModelContainer) throws -> RepairSnapshot {
        var snapshot = try F.snapshot(container)
        snapshot.blobs.removeAll { $0.kind == .thumbnail }
        return snapshot
    }

    /// The store file of `store`, opened by a new container.
    static func reopened(_ store: TemporaryStore) throws -> ModelContainer {
        try TestSupport.makeContainerOnDisk(at: store.folder.appending(path: "Repair.store"))
    }

    // MARK: B2: a kill and a repetition

    /// Killed after the metadata, or after k documents: the store holds the whole tag tree and whole documents only;
    /// importing the folder again completes it, and the result equals an import that was never stopped.
    @Test(arguments: [0, 1, 3])
    func aKillLeavesWholeUnitsAndASecondImportCompletes(documents: Int) async throws {
        let folder = try await F.archive(Self.archive)
        let straight = try F.store()
        try await F.importing(folder, into: straight)
        let expected = try Self.comparable(straight)

        let store = try TemporaryStore()
        defer { store.remove() }
        let turns = Mutex(0)
        let hooks = ArchiveImporter.Hooks(beforeDocument: { _ in
            if turns.withLock({
                $0 += 1
                return $0
            }) > documents {
                throw Killed()
            }
        })
        let (_, killed) = try await F.importing(folder, into: store.container, hooks: hooks)
        guard case .failed = killed.end else {
            Issue.record("\(killed.end)")
            return
        }
        #expect(killed.imported == documents)

        let reopened = try Self.reopened(store)
        let partial = try Self.comparable(reopened)
        #expect(partial.metadata == expected.metadata, "the whole tree, parents included")
        #expect(partial.documents == Array(expected.documents.prefix(documents)), "whole documents, oldest first")
        #expect(partial.blobs.count == documents * 2, "each with its file and text")
        #expect(partial.blobs.allSatisfy { $0.linkedDocumentInstanceID != nil })

        let (summary, report) = try await F.importing(folder, into: reopened)
        #expect(summary.new == 5 - documents && summary.present.count == documents)
        #expect(report.end == .finished && report.imported == 5 - documents)
        #expect((report.insertedTags, report.insertedCorrespondents) == (0, 0), "present, not inserted again")
        #expect(try Self.comparable(reopened) == expected)
        let repair = try F.repair(reopened)
        #expect(repair.plan.isEmpty && repair.saves == 0, "\(repair.plan)")
    }

    /// All tags to insert go into one save with their parents. Killed before the tags' save, the store has none;
    /// killed at the next save after it (a second save of tags, if there were one, or the correspondents'), the tree
    /// is complete, parents included.
    @Test(arguments: [1, 2])
    func tagsAndTheirParentsAreOneSave(killedAtSave number: Int) async throws {
        let folder = try await F.archive(Self.archive)
        let store = try TemporaryStore()
        defer { store.remove() }
        let saves = Mutex(0)
        let hooks = ArchiveImporter.Hooks(beforeSave: { _ in
            if saves.withLock({
                $0 += 1
                return $0
            }) == number {
                throw Killed()
            }
        })
        let (_, killed) = try await F.importing(folder, into: store.container, hooks: hooks)
        #expect(killed.saves == number - 1)
        let tags = try Self.comparable(try Self.reopened(store)).metadata
        guard number == 2 else {
            #expect(tags.isEmpty)
            return
        }
        #expect(tags.map(\.instanceID) == [uuid(30), uuid(31), uuid(32), uuid(33)])
        #expect(tags.map(\.parentInstanceID) == [nil, uuid(30), uuid(31), nil])
    }

    /// Killed between the metadata and the documents of an import that used existing records: the second import
    /// computes the same mapping from the store and links the documents to the store's records.
    @Test func afterAKillTheSameRecordsAreUsedAgain() async throws {
        let folder = try await F.archive(P.archive)
        let target = try P.storeWithTheSameNames()
        let (_, killed) = try await F.importing(
            folder, into: target, hooks: .init(afterMetadata: { throw Killed() }))
        #expect(killed.imported == 0 && killed.insertedTags == 1)
        #expect(try F.snapshot(target).documents.isEmpty)

        let (_, report) = try await F.importing(folder, into: target)
        #expect(report.imported == 1 && report.insertedTags == 0)
        #expect(Set(report.used.map(\.store)) == [uuid(50), uuid(60), uuid(70)])
        let document = try #require(try F.snapshot(target).document(1))
        #expect(document.correspondent == uuid(50) && document.documentType == uuid(60))
        #expect(document.tags == [uuid(70), uuid(31)])
        #expect(try F.snapshot(target).metadata.count == 4)
    }

    /// A repair run between the metadata and the documents (the repair follows every save) changes nothing, also
    /// when the import used existing records, and the import ends as without it.
    @Test func aRepairRunBetweenMetadataAndDocumentsChangesNothing() async throws {
        let folder = try await F.archive(P.archive)
        let straight = try P.storeWithTheSameNames()
        try await F.importing(folder, into: straight)

        let target = try P.storeWithTheSameNames()
        let repairs = Mutex<[RepairReport]>([])
        let hooks = ArchiveImporter.Hooks(afterMetadata: {
            let report = try F.repair(target)
            repairs.withLock { $0.append(report) }
        })
        let (_, report) = try await F.importing(folder, into: target, hooks: hooks)
        #expect(report.end == .finished && report.imported == 1)
        let between = try #require(repairs.withLock { $0 }.first)
        #expect(between.plan.isEmpty && between.saves == 0 && between.failed.isEmpty, "\(between.plan)")
        #expect(try Self.comparable(target) == Self.comparable(straight))
        #expect(try Self.comparable(target).metadata.count == 4)
    }

    // MARK: A concurrent edit of a used record

    /// A store with a correspondent, a type and a root tag of the archive's names (`P.archive`), on disk.
    static func storeWithUsedRecords() throws -> TemporaryStore {
        let store = try TemporaryStore()
        try StoreSeeder.insert(
            RepairSnapshot(metadata: [
                correspondent(50, "Telekom"), metadata(.documentType, 60, "Rechnung"), tag(70, "haus"),
            ]), into: store.container)
        return store
    }

    /// Writes `value` into the match pattern of the store's one used record of `kind`, in a context of its own.
    static func edit(_ kind: MetadataKind, pattern value: String, in container: ModelContainer) throws {
        let context = ModelContext(container)
        switch kind {
        case .tag:
            for tag in try context.fetch(FetchDescriptor<DokumentumCore.Tag>()) where tag.instanceID == uuid(70) {
                tag.matchPattern = value
            }
        case .correspondent:
            for record in try context.fetch(FetchDescriptor<Correspondent>()) { record.matchPattern = value }
        case .documentType:
            for record in try context.fetch(FetchDescriptor<DocumentType>()) { record.matchPattern = value }
        }
        try context.save()
    }

    /// The match pattern of the store's one used record of `kind`.
    static func pattern(of kind: MetadataKind, in context: ModelContext) throws -> String? {
        switch kind {
        case .tag:
            try context.fetch(FetchDescriptor<DokumentumCore.Tag>()).first { $0.instanceID == uuid(70) }?.matchPattern
        case .correspondent: try context.fetch(FetchDescriptor<Correspondent>()).first?.matchPattern
        case .documentType: try context.fetch(FetchDescriptor<DocumentType>()).first?.matchPattern
        }
    }

    /// Another context edits the used tag, correspondent or type (one kind per case, so each kind's rows are read
    /// again on their own) after the importer read it and before it saves the document: the edit stays, and the
    /// document is linked to the record. The importer's save would write that row for the inverse relationship, and
    /// a context that saves over a row changed since it read it writes back the whole row, so it reads the row again,
    /// discards its work and does the document again.
    @Test(arguments: [MetadataKind.tag, .correspondent, .documentType])
    func anEditOfAUsedRecordBetweenReadAndSaveSurvives(kind: MetadataKind) async throws {
        let folder = try await F.archive(P.archive)
        let store = try Self.storeWithUsedRecords()
        defer { store.remove() }
        let edits = Mutex(0)
        let hooks = ArchiveImporter.Hooks(beforeSave: { step in
            guard step == .document(uuid(1)),
                edits.withLock({
                    $0 += 1
                    return $0
                }) == 1
            else { return }
            try Self.edit(kind, pattern: "edited meanwhile", in: store.container)
        })
        let (_, report) = try await F.importing(folder, into: store.container, hooks: hooks)
        #expect(report.end == .finished && report.imported == 1)
        #expect(report.redone == 1)
        #expect(edits.withLock { $0 } == 2, "the document was done again")

        let context = ModelContext(try Self.reopened(store))
        for other in MetadataKind.allCases {
            #expect(try Self.pattern(of: other, in: context) == (other == kind ? "edited meanwhile" : ""), "\(other)")
        }
        let document = try #require(try context.fetch(FetchDescriptor<Document>()).first)
        #expect(document.correspondent?.instanceID == uuid(50))
        #expect(document.documentType?.instanceID == uuid(60))
        #expect(Set((document.tags ?? []).map(\.instanceID)) == [uuid(70), uuid(31)])
        #expect(try context.fetchCount(FetchDescriptor<Document>()) == 1)
    }

    /// The same for the tags' save: the store's tag that a new child hangs under is edited before the save.
    @Test func anEditOfAUsedParentBeforeTheTagsSaveSurvives() async throws {
        let folder = try await F.archive(P.archive)
        let store = try TemporaryStore()
        defer { store.remove() }
        try StoreSeeder.insert(RepairSnapshot(metadata: [tag(70, "haus")]), into: store.container)
        let edits = Mutex(0)
        let hooks = ArchiveImporter.Hooks(beforeSave: { step in
            guard step == .tags,
                edits.withLock({
                    $0 += 1
                    return $0
                }) == 1
            else { return }
            let context = ModelContext(store.container)
            for tag in try context.fetch(FetchDescriptor<DokumentumCore.Tag>()) { tag.colorHex = "#00FF00" }
            try context.save()
        })
        let (_, report) = try await F.importing(folder, into: store.container, hooks: hooks)
        #expect(report.end == .finished && report.redone == 1 && report.insertedTags == 1)
        let tags = try ModelContext(try Self.reopened(store)).fetch(FetchDescriptor<DokumentumCore.Tag>())
        #expect(tags.first { $0.instanceID == uuid(70) }?.colorHex == "#00FF00")
        #expect(tags.first { $0.instanceID == uuid(31) }?.parent?.instanceID == uuid(70))
        #expect(tags.count == 2)
    }

    /// A used record that another context deletes after the importer read it and before it saves the document: the
    /// document is done again without the reference, which is counted, and the delete stays.
    @Test func aUsedRecordDeletedBetweenReadAndSaveDropsTheReference() async throws {
        let folder = try await F.archive(P.archive)
        let store = try Self.storeWithUsedRecords()
        defer { store.remove() }
        let turns = Mutex(0)
        let hooks = ArchiveImporter.Hooks(beforeSave: { step in
            guard step == .document(uuid(1)),
                turns.withLock({
                    $0 += 1
                    return $0
                }) == 1
            else { return }
            let context = ModelContext(store.container)
            for record in try context.fetch(FetchDescriptor<Correspondent>()) { context.delete(record) }
            try context.save()
        })
        let (_, report) = try await F.importing(folder, into: store.container, hooks: hooks)
        #expect(report.end == .finished && report.imported == 1, "\(report.end)")
        #expect(report.redone == 1)
        #expect(turns.withLock { $0 } == 2, "the document was done again")
        #expect(report.droppedReferences == 1)

        let context = ModelContext(try Self.reopened(store))
        let document = try #require(try context.fetch(FetchDescriptor<Document>()).first)
        #expect(document.correspondent == nil)
        #expect(document.documentType?.instanceID == uuid(60), "the other references are linked")
        #expect(Set((document.tags ?? []).map(\.instanceID)) == [uuid(70), uuid(31)])
        #expect(try context.fetchCount(FetchDescriptor<Document>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<Correspondent>()) == 0, "the delete stays")
    }

    /// The check before a save reads every row the step captured, also one that is not in the context's
    /// `changedModelsArray`: the guard does not rest on what Core Data lists there (`ArchiveImportLinkMeasurement`).
    /// Here the context read a tag and links nothing to it; another context edits the tag; the save is refused.
    @Test func theCheckBeforeASaveCoversEveryCapturedRow() throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        try StoreSeeder.insert(RepairSnapshot(metadata: [tag(70, "haus")]), into: store.container)
        let importer = F.importer(store.container)

        let context = ModelContext(store.container)
        context.autosaveEnabled = false
        var existing = ArchiveImporter.Existing()
        existing.capture(try #require(try context.fetch(FetchDescriptor<DokumentumCore.Tag>()).first))
        context.insert(Correspondent(name: "Stadtwerke"))
        #expect(!context.changedModelsArray.contains { $0 is DokumentumCore.Tag }, "the tag is not part of the save")

        try Self.edit(.tag, pattern: "edited meanwhile", in: store.container)
        #expect(try importer.saveChecked(context, existing: existing) == false)
        let reopened = ModelContext(try Self.reopened(store))
        #expect(try reopened.fetchCount(FetchDescriptor<Correspondent>()) == 0, "nothing was saved")
        #expect(try Self.pattern(of: .tag, in: reopened) == "edited meanwhile")

        // Unchanged rows let the save through.
        let second = ModelContext(store.container)
        second.autosaveEnabled = false
        var unchanged = ArchiveImporter.Existing()
        unchanged.capture(try #require(try second.fetch(FetchDescriptor<DokumentumCore.Tag>()).first))
        second.insert(Correspondent(name: "Stadtwerke"))
        #expect(try importer.saveChecked(second, existing: unchanged))
        #expect(try ModelContext(try Self.reopened(store)).fetchCount(FetchDescriptor<Correspondent>()) == 1)
    }

    // MARK: The end of the retry

    /// Another context edits a used record before every save of the document: after five attempts the step gives
    /// up and the import ends `.failed`. Nothing of the document is in the store, the last edit stays, the metadata
    /// saved before stays, and importing the folder again completes it.
    @Test func aDocumentThatMeetsAnotherSaveFiveTimesEndsTheImport() async throws {
        let folder = try await F.archive(P.archive)
        let store = try Self.storeWithUsedRecords()
        defer { store.remove() }
        let turns = Mutex(0)
        let hooks = ArchiveImporter.Hooks(beforeSave: { step in
            guard step == .document(uuid(1)) else { return }
            let turn = turns.withLock {
                $0 += 1
                return $0
            }
            try Self.edit(.correspondent, pattern: "edit \(turn)", in: store.container)
        })
        let (_, report) = try await F.importing(folder, into: store.container, hooks: hooks)
        #expect(report.end == .failed(code: Log.code(of: ArchiveImporter.TooManyConcurrentSaves())), "\(report.end)")
        #expect(report.redone == 5 && report.imported == 0)
        #expect(turns.withLock { $0 } == 5, "five attempts, no sixth")
        #expect(report.saves == 1 && report.insertedTags == 1, "the tags' save before it stays")

        let reopened = try Self.reopened(store)
        let context = ModelContext(reopened)
        #expect(try context.fetchCount(FetchDescriptor<Document>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DocumentFile>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DocumentText>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DocumentThumbnail>()) == 0)
        #expect(try Self.pattern(of: .correspondent, in: context) == "edit 5", "the last edit stays")
        #expect(try context.fetchCount(FetchDescriptor<DokumentumCore.Tag>()) == 2)

        let (_, second) = try await F.importing(folder, into: reopened)
        #expect(second.end == .finished && second.imported == 1 && second.redone == 0)
        #expect(try Self.pattern(of: .correspondent, in: ModelContext(reopened)) == "edit 5")
    }

    /// The same for the tags' save: the store's tag that a new child hangs under is edited before every save. No tag
    /// is inserted, nothing after the tags is, and the last edit stays.
    @Test func aTagsSaveThatMeetsAnotherSaveFiveTimesEndsTheImport() async throws {
        let folder = try await F.archive(P.archive)
        let store = try TemporaryStore()
        defer { store.remove() }
        try StoreSeeder.insert(RepairSnapshot(metadata: [tag(70, "haus")]), into: store.container)
        let turns = Mutex(0)
        let hooks = ArchiveImporter.Hooks(beforeSave: { step in
            guard step == .tags else {
                Issue.record("a save after the tags': \(step)")
                return
            }
            let turn = turns.withLock {
                $0 += 1
                return $0
            }
            try Self.edit(.tag, pattern: "edit \(turn)", in: store.container)
        })
        let (_, report) = try await F.importing(folder, into: store.container, hooks: hooks)
        #expect(report.end == .failed(code: Log.code(of: ArchiveImporter.TooManyConcurrentSaves())), "\(report.end)")
        #expect(report.redone == 5 && report.saves == 0 && report.imported == 0)
        #expect(turns.withLock { $0 } == 5, "five attempts, no sixth")

        let reopened = try Self.reopened(store)
        let context = ModelContext(reopened)
        let tags = try context.fetch(FetchDescriptor<DokumentumCore.Tag>())
        #expect(tags.map(\.instanceID) == [uuid(70)], "no tag without its parent, none at all")
        #expect(tags.first?.matchPattern == "edit 5", "the last edit stays")
        #expect(try context.fetchCount(FetchDescriptor<Correspondent>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DocumentType>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<Document>()) == 0)

        let (_, second) = try await F.importing(folder, into: reopened)
        #expect(second.end == .finished && second.imported == 1 && second.insertedTags == 1)
    }

    // MARK: The store after the check

    /// The mapping is computed again at each kind's save, not taken from the check: a correspondent of the archive's
    /// name that reaches the store between `check` and `run` is used, and none is inserted.
    @Test func aRecordThatArrivesBetweenCheckAndRunIsUsed() async throws {
        let folder = try await F.archive(P.archive)
        let target = try F.store()
        let importer = F.importer(target)
        let check = try await importer.check(folder)
        #expect(check.summary.newCorrespondents == 1 && check.summary.used.isEmpty)

        try StoreSeeder.insert(RepairSnapshot(metadata: [correspondent(50, "Telekom")]), into: target)
        let report = await importer.run(check)
        #expect(report.end == .finished && report.imported == 1)
        #expect(report.insertedCorrespondents == 0)
        #expect(report.used.map(\.store) == [uuid(50)])
        let after = try F.snapshot(target)
        #expect(after.document(1)?.correspondent == uuid(50))
        #expect(after.metadata.filter { $0.kind == .correspondent }.map(\.instanceID) == [uuid(50)])
    }

    /// A used record that is deleted before the document's turn drops the reference, counted; one that became a
    /// tombstone meanwhile is still linked (the repair re-points it).
    @Test func aDeletedUsedRecordDropsTheReferenceAndATombstoneIsLinked() async throws {
        let folder = try await F.archive(P.archive)
        let target = try P.storeWithTheSameNames()
        let hooks = ArchiveImporter.Hooks(beforeDocument: { _ in
            let context = ModelContext(target)
            for record in try context.fetch(FetchDescriptor<Correspondent>()) { context.delete(record) }
            for record in try context.fetch(FetchDescriptor<DocumentType>()) {
                (record.mergedIntoID, record.mergedAt) = (uuid(999), at(5))
            }
            try context.save()
        })
        let (_, report) = try await F.importing(folder, into: target, hooks: hooks)
        #expect(report.end == .finished && report.imported == 1)
        #expect(report.droppedReferences == 1)
        let document = try #require(try F.snapshot(target).document(1))
        #expect(document.correspondent == nil)
        #expect(document.documentType == uuid(60))
        #expect(document.tags == [uuid(70), uuid(31)])
    }

    // MARK: A group of one id (pklnx/dokumentum-legacy#381)

    /// The read seam: `document.pdf` of the document `instance` runs `action` first, then every file is read as it is.
    static func onReadingPDF(
        of instance: Int, in folder: URL, _ action: @escaping @Sendable () throws -> Void
    ) throws -> ArchiveImporter.Hooks {
        let name = try F.folder(of: instance, in: folder).lastPathComponent
        return ArchiveImporter.Hooks(read: { url in
            if url.lastPathComponent == "document.pdf", url.deletingLastPathComponent().lastPathComponent == name {
                try action()
            }
            return try Data(contentsOf: url)
        })
    }

    /// T8 (B1): a kill inside a group. The run's read of L's (the second member's) `document.pdf` throws, after K's
    /// was read: the store, opened again, holds no row of the group, and the next import inserts both. This pins
    /// **no save before every member is read**: a run that reads and saves one member at a time leaves K, and every
    /// later import then lists L as present by its `id` while L is missing.
    @Test func aKillInsideAGroupLeavesNoneOfIt() async throws {
        let (folder, _, _) = try await P.twoCopies()
        let store = try TemporaryStore()
        defer { store.remove() }
        let check = try await F.importer(store.container).check(folder)
        #expect(check.summary.new == 2)
        let killing = F.importer(store.container, hooks: try Self.onReadingPDF(of: 2, in: folder) { throw Killed() })
        let killed = await killing.run(check)
        guard case .failed = killed.end else {
            Issue.record("\(killed.end)")
            return
        }
        #expect(killed.imported == 0 && killed.saves == 0)

        let reopened = try Self.reopened(store)
        #expect(try F.snapshot(reopened).documents.isEmpty)
        #expect(try F.snapshot(reopened).blobs.isEmpty)
        let (summary, report) = try await F.importing(folder, into: reopened)
        #expect(summary.new == 2 && summary.present.isEmpty)
        #expect(report.end == .finished && report.imported == 2 && report.present.isEmpty)
        #expect(Set(try F.snapshot(reopened).documents.map(\.instanceID)) == [uuid(1), uuid(2)])
    }

    /// T9: a row of the archive document's `id` that reaches the store between `check` and `run` (at the document's
    /// turn) makes it another copy: the run decides again and inserts nothing.
    @Test func aRowOfTheIDThatArrivesBetweenCheckAndRunMakesItAnotherCopy() async throws {
        let folder = try await F.archive(P.archive)
        let target = try F.store()
        let check = try await F.importer(target).check(folder)
        #expect(check.summary.new == 1)
        let arrived = Mutex(false)
        let hooks = ArchiveImporter.Hooks(beforeDocument: { _ in
            guard !arrived.withLock({ $0 }) else { return }
            arrived.withLock { $0 = true }
            try StoreSeeder.insert(RepairSnapshot(documents: [document(9, id: 1001)]), into: target)
        })
        let report = await F.importer(target, hooks: hooks).run(check)
        #expect(report.end == .finished && report.imported == 0)
        #expect(report.present.map(\.instanceID) == [uuid(1)] && report.anotherCopies == 1)
        #expect(try F.snapshot(target).documents.map(\.instanceID) == [uuid(9)])
    }

    /// T13 (N4): the group decides again after its reads. While K's PDF is read, another context saves a row of the
    /// group's `id`; the group then inserts nothing, and both members are listed as other copies.
    @Test func aRowOfTheIDSavedDuringTheReadsIsSeen() async throws {
        let (folder, _, _) = try await P.twoCopies()
        let target = try F.store()
        let check = try await F.importer(target).check(folder)
        #expect(check.summary.new == 2)
        let hooks = try Self.onReadingPDF(of: 1, in: folder) {
            try StoreSeeder.insert(RepairSnapshot(documents: [document(9, id: 1001)]), into: target)
        }
        let report = await F.importer(target, hooks: hooks).run(check)
        #expect(report.end == .finished && report.imported == 0 && report.saves == 0)
        #expect(report.present.map(\.instanceID) == [uuid(1), uuid(2)] && report.anotherCopies == 2)
        #expect(try F.snapshot(target).documents.map(\.instanceID) == [uuid(9)])
    }

    /// Review N1 of pklnx/dokumentum-legacy#381: a member is inserted only if it is `.insert` at both decisions. L is a conflict at the first
    /// (the store has a stray file record with L's file `instanceID`); that record is deleted while K's PDF is read.
    /// L stays a conflict: its files were never read, and inserted it would lack its PDF.
    @Test func aMemberThatTurnsIntoAnInsertAtTheSecondDecisionIsNotInserted() async throws {
        let (folder, _, _) = try await P.twoCopies()
        let target = try F.store(RepairSnapshot(blobs: [blob(.file, 41, documentID: 77)]))
        let check = try await F.importer(target).check(folder)
        #expect(check.summary.new == 1 && check.summary.conflicts.map(\.instanceID) == [uuid(2)])
        let hooks = try Self.onReadingPDF(of: 1, in: folder) {
            let context = ModelContext(target)
            for file in try context.fetch(FetchDescriptor<DocumentFile>()) { context.delete(file) }
            try context.save()
        }
        let report = await F.importer(target, hooks: hooks).run(check)
        #expect(report.end == .finished && report.imported == 1 && report.withoutPDF.isEmpty)
        #expect(report.conflicts.map(\.instanceID) == [uuid(2)])
        let after = try F.snapshot(target)
        #expect(after.documents.map(\.instanceID) == [uuid(1)])
        #expect(after.blobs.filter { $0.kind == .file }.map(\.instanceID) == [uuid(40)])
    }

    // MARK: Cancel and errors

    /// Cancelled from the progress callback after the first document: the report says so and names what was
    /// imported, which stays; importing the folder again continues.
    @Test func aCancellationKeepsWhatWasImported() async throws {
        let folder = try await F.archive(Self.archive)
        let target = try F.store()
        let importer = F.importer(target)
        let check = try await importer.check(folder)
        // Its own task, so the cancellation the callback signals reaches the import and not the test.
        let report = await Task {
            await importer.run(check) { progress in
                if progress.done == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }.value
        #expect(report.end == .cancelled)
        #expect(report.imported == 1)
        #expect(try F.snapshot(target).documents.map(\.instanceID) == [uuid(1)])
        #expect(try F.snapshot(target).metadata.count == 5)

        let (_, second) = try await F.importing(folder, into: target)
        #expect(second.end == .finished && second.imported == 4 && second.present.count == 1)
    }

    /// An archive of `P.archive` with two saved views: one whose chip names the root tag, one this build cannot read.
    static func archiveWithSavedViews() async throws -> URL {
        let source = try F.store(P.archive)
        let context = ModelContext(source)
        let chip = try #require(SavedViewCriteria(text: "", tokens: [.tag(uuid(30))])).storedValue
        let newer = #"{"text":"","tokens":[],"v":2}"#
        for (instance, filter) in [(1, chip), (2, newer)] {
            let view = SavedView(name: "View \(instance)", filter: filter, sortOrder: instance, createdAt: at(instance))
            view.instanceID = uuid(instance)
            context.insert(view)
        }
        try context.save()
        return try await F.archive(of: source)
    }

    /// Cancelled from the progress callback after the last document: the saved views are not inserted, the report
    /// ends `.cancelled`, and importing the folder again inserts them.
    @Test func aCancellationAfterTheLastDocumentLeavesTheSavedViewsOut() async throws {
        let folder = try await Self.archiveWithSavedViews()
        let target = try F.store()
        let importer = F.importer(target)
        let check = try await importer.check(folder)
        #expect(check.summary.newSavedViews == 2)
        // Its own task, so the cancellation the callback signals reaches the import and not the test.
        let report = await Task {
            await importer.run(check) { progress in
                if progress.done == progress.total { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }.value
        #expect(report.end == .cancelled)
        #expect(report.imported == 1 && report.insertedSavedViews == 0)
        #expect(try ModelContext(target).fetchCount(FetchDescriptor<SavedView>()) == 0)

        let (_, second) = try await F.importing(folder, into: target)
        #expect(second.end == .finished && second.insertedSavedViews == 2 && second.present.count == 1)
    }

    /// The saved views' save fails (a seam that throws before it): the report counts no view as inserted, rewritten
    /// or unreadable, because none is in the store.
    @Test func aFailedSaveOfTheSavedViewsCountsNone() async throws {
        let folder = try await Self.archiveWithSavedViews()
        let store = try TemporaryStore()
        defer { store.remove() }
        try StoreSeeder.insert(RepairSnapshot(metadata: [tag(70, "haus")]), into: store.container)
        let hooks = ArchiveImporter.Hooks(beforeSave: { step in
            if step == .savedViews { throw Killed() }
        })
        let (_, failed) = try await F.importing(folder, into: store.container, hooks: hooks)
        guard case .failed = failed.end else {
            Issue.record("\(failed.end)")
            return
        }
        #expect(failed.imported == 1)
        #expect(failed.insertedSavedViews == 0 && failed.rewrittenSavedViews == 0)
        #expect(failed.unrewrittenSavedViews.isEmpty)
        let reopened = try Self.reopened(store)
        #expect(try ModelContext(reopened).fetchCount(FetchDescriptor<SavedView>()) == 0)

        let (_, second) = try await F.importing(folder, into: reopened)
        #expect(second.end == .finished && second.insertedSavedViews == 2 && second.rewrittenSavedViews == 1)
        #expect(second.unrewrittenSavedViews == [.init(instanceID: uuid(2), name: "View 2")])
    }

    /// A cancelled check throws `CancellationError` and writes nothing.
    @Test func aCancelledCheckThrows() async throws {
        let folder = try await F.archive(Self.archive)
        let target = try F.store()
        let importer = F.importer(target)
        let check = Task {
            try await importer.check(folder) { progress in
                if progress.done == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await check.value }
        #expect(try F.snapshot(target) == RepairSnapshot())
    }

    /// An error through the read seam at the third document's PDF: the import ends failed with the error's code, the
    /// two documents before it stay, and nothing of the third is in the store.
    @Test func anErrorEndsTheImportAndKeepsWhatWasSaved() async throws {
        let folder = try await F.archive(Self.archive)
        let target = try F.store()
        let importer = F.importer(target)
        let check = try await importer.check(folder)
        let third = try F.folder(of: 3, in: folder).lastPathComponent
        let failing = F.importer(
            target,
            hooks: .init(read: { url in
                if url.lastPathComponent == "document.pdf", url.deletingLastPathComponent().lastPathComponent == third {
                    throw CocoaError(.fileReadNoPermission)
                }
                return try Data(contentsOf: url)
            }))
        let report = await failing.run(check)
        #expect(report.end == .failed(code: "NSCocoaErrorDomain 257"))
        #expect(report.imported == 2)
        let after = try Self.comparable(target)
        #expect(after.documents.map(\.instanceID) == [uuid(1), uuid(2)])
        #expect(after.blobs.count == 4)

        let second = await importer.run(check)
        #expect(second.end == .finished && second.imported == 3)
    }

    // MARK: What follows the saves

    /// Device-local state is keyed by `instanceID` (and the trash sighting by `deletedAt` too), which the import
    /// restores: a sighting of the trashed document and this device's failure counter still name the imported
    /// record.
    @Test func deviceLocalStateStillNamesTheImportedRecord() async throws {
        let source = try F.store(RepairSnapshot(documents: [document(1)]))
        let context = ModelContext(source)
        for document in try context.fetch(FetchDescriptor<Document>()) {
            (document.deletedAt, document.processingStateRaw) = (at(77), "failed")
        }
        try context.save()
        let folder = try await F.archive(of: source)

        let suite = TestDefaultsSuite(topic: "ArchiveImport")
        defer { suite.remove() }
        let sightings = TrashSightings(defaultsSuite: suite.name)
        let key = TrashSighting.Key(instanceID: uuid(1), deletedAt: at(77))
        sightings.replace(with: [key: at(80)])
        let failures = ProcessingFailures(defaultsSuite: suite.name)
        #expect(failures.increment(for: uuid(1)) == 1)

        let target = try F.store()
        let (_, report) = try await F.importing(folder, into: target)
        #expect(report.imported == 1)
        let imported = try F.document(1, in: target)
        let importedKey = TrashSighting.Key(
            instanceID: imported.instanceID, deletedAt: try #require(imported.deletedAt))
        #expect(sightings.all == [importedKey: at(80)], "the sighting names the imported document")
        #expect(failures.count(for: imported.instanceID) == 1)
    }

    /// On a store on disk a PDF above the external-storage threshold is inserted byte for byte.
    @Test func aLargePDFGoesToExternalStorageByteForByte() async throws {
        let source = try F.store(
            RepairSnapshot(documents: [document(1)], blobs: [blob(.file, 40, documentID: 1, linkedTo: 1)]))
        let pdf = ArchiveExportFixtures.noisePDF(pages: 1, bytesPerPage: 600_000)
        let context = ModelContext(source)
        for file in try context.fetch(FetchDescriptor<DocumentFile>()) { file.pdfData = pdf }
        try context.save()
        let folder = try await F.archive(of: source)

        let store = try TemporaryStore()
        defer { store.remove() }
        let (_, report) = try await F.importing(folder, into: store.container)
        #expect(report.imported == 1)
        let external = store.folder.appending(path: ".Repair_SUPPORT/_EXTERNAL_DATA")
        #expect(
            !((try? FileManager.default.contentsOfDirectory(atPath: external.path)) ?? []).isEmpty,
            "the PDF is in external storage")
        let imported = try F.document(1, in: try Self.reopened(store))
        #expect(imported.file?.pdfData == pdf)
        #expect(imported.thumbnail?.imageData?.isEmpty == false)
    }

    /// The queue takes the imported rows that are not `done`: `pending`, `processing`, `classify` and `failed` rows
    /// (the last below this device's three attempts) end `done` under this device's claim, and a `done` row is left
    /// alone.
    @Test func theQueueFinishesTheImportedRows() async throws {
        let states = ["pending", "processing", "classify", "failed", "done"]
        let source = try F.store(
            RepairSnapshot(
                documents: states.indices.map { document($0 + 1) },
                blobs: states.indices.flatMap {
                    [
                        blob(.file, 40 + $0, documentID: $0 + 1, linkedTo: $0 + 1),
                        blob(.text, 50 + $0, documentID: $0 + 1, linkedTo: $0 + 1),
                    ]
                }))
        let context = ModelContext(source)
        for document in try context.fetch(FetchDescriptor<Document>()) {
            let index = try #require((1...5).first { uuid($0) == document.instanceID })
            document.processingStateRaw = states[index - 1]
            document.file?.pdfData = TestPDF.make(pages: ["Seite \(index)"])
            document.text?.extractedText = ["classify", "done"].contains(states[index - 1]) ? "fertig" : ""
        }
        try context.save()
        let folder = try await F.archive(of: source)

        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock(F.importedAt)
        let (_, imported) = try await F.importing(folder, into: store.container)
        #expect(imported.imported == 5)
        #expect(try store.row(uuid(5)).deviceID == "" && store.row(uuid(1)).deviceID == F.device)
        clock.advance(by: 60)
        let report = await store.queue(F.device, clock: clock).run()
        #expect(report.waiting == 0 && report.failed == 0 && report.failures == 0, "\(report)")
        for instance in 1...5 {
            let row = try store.row(uuid(instance))
            #expect(row.stateRaw == "done", "\(states[instance - 1])")
            #expect(row.deviceID == (instance == 5 ? "" : F.device))
        }
        #expect(try store.text(of: uuid(5)).text == "fertig")
    }
}
