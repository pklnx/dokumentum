import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// What the backup import puts into the store (pklnx/dokumentum-legacy#268, part 1; plan, Revision 3, "Approach" and "Tests", part 1). The
/// archives are folders `ArchiveExporter` wrote for a seeded source store; expected values are the seeds, read from
/// the target store's models, and for whole documents the second export's files.
struct ArchiveImporterTests {
    typealias F = ArchiveImportFixtures
    typealias E = ArchiveExportFixtures

    // MARK: Round trip

    /// Export, import into an empty store, export again: the folders are equal file by file (the exporter's clock is
    /// fixed, so `exportedAt` and the top-level name are equal too), the repair applies nothing, and a second import
    /// saves nothing. The seeds are the exporter's (every field at its default and at a distinct value, a trashed
    /// document, tombstones and chains), settled by one repair run first; the queue never runs, so no row changes
    /// between the exports.
    @Test func aRoundTripReproducesTheFolder() async throws {
        let source = try TestSupport.makeContainer()
        let context = ModelContext(source)
        let seeds = try ArchiveExporterTests.seed(context)
        // A file record without data is written as `file` without `document.pdf`, and such a document is imported
        // without a file record (`aFileRecordWithoutPDFIsImportedWithoutAFile`): the round trip has none.
        context.delete(try #require(seeds.blank.file))
        try context.save()
        _ = try F.repair(source)
        let first = try await F.archive(of: source)

        let target = try TestSupport.makeContainer()
        let (summary, report) = try await F.importing(first, into: target)
        #expect(summary.new == 3)
        #expect(summary.newTags == 2 && summary.newCorrespondents == 2 && summary.newDocumentTypes == 2)
        #expect(summary.newSavedViews == 2)
        #expect(summary.used.isEmpty, "nothing can match by name in an empty store")
        #expect(report.end == .finished)
        #expect(report.imported == 3)
        #expect(report.insertedTags == 2 && report.insertedCorrespondents == 2 && report.insertedDocumentTypes == 2)
        #expect(report.insertedSavedViews == 2)
        #expect(report.saves == 7, "three kinds of metadata, three documents, the saved views")
        #expect(report.waitingWithoutText.map(\.instanceID) == [seeds.plain.instanceID])

        let second = try await F.archive(of: target)
        #expect(try F.differences(first, second).isEmpty)
        #expect(try F.files(in: second).count == 11, "the README, the manifest, four lists, five document files")

        // The trashed document is back in the Trash with its `deletedAt`; tombstones are tombstones.
        let imported = ModelContext(target)
        let documents = try imported.fetch(FetchDescriptor<Document>())
        let full = try #require(documents.first { $0.instanceID == seeds.full.instanceID })
        // The archive's dates are built by `CopyDates` (at or just above the millisecond, pklnx/dokumentum-legacy#339), so the expected date is
        // too: the plain `Date(timeIntervalSince1970: 1_700_000_200.5)` would be one step lower for some values.
        #expect(full.deletedAt == CopyDates.wholeMilliseconds(Date(timeIntervalSince1970: 1_700_000_200.5)))
        #expect(full.thumbnail?.imageData != nil, "a thumbnail is rendered at insert")
        #expect(full.thumbnail?.documentID == full.id)
        #expect(full.file?.documentID == full.id && full.text?.documentID == full.id)
        #expect(try imported.fetch(FetchDescriptor<DokumentumCore.Tag>()).count { $0.mergedIntoID != nil } == 1)

        let repair = try F.repair(target)
        #expect(repair.plan.isEmpty && repair.saves == 0 && repair.failed.isEmpty, "\(repair.plan)")
        #expect(repair.counts.idGroupsWithSeveralRecords == 0)

        let before = try F.rows(target)
        let (again, repeated) = try await F.importing(first, into: target)
        #expect(again.new == 0 && again.present.count == 3)
        #expect(repeated.saves == 0 && repeated.imported == 0 && repeated.present.count == 3)
        #expect(repeated.insertedSavedViews == 0)
        #expect(try F.rows(target) == before)
        #expect(try F.differences(first, try await F.archive(of: target)).isEmpty)
    }

    // MARK: P2: the existing record of the same name

    /// One document that names a correspondent, a type, a root tag and a tag below it.
    static let archive = RepairSnapshot(
        documents: [document(1, correspondent: 10, type: 20, tags: [30, 31])],
        metadata: [
            correspondent(10, "telekom"), metadata(.documentType, 20, "RECHNUNG"), tag(30, "Haus"),
            tag(31, "Strom", parent: 30),
        ],
        blobs: [blob(.file, 40, documentID: 1, linkedTo: 1), blob(.text, 41, documentID: 1, linkedTo: 1)])

    /// A store with a correspondent, a type and a root tag of those names under other `instanceID`s, each with a
    /// colour or a matching rule of its own.
    static func storeWithTheSameNames() throws -> ModelContainer {
        let container = try F.store(
            RepairSnapshot(metadata: [
                correspondent(50, "Telekom"), metadata(.documentType, 60, "Rechnung"), tag(70, "haus"),
            ]))
        let context = ModelContext(container)
        for record in try context.fetch(FetchDescriptor<Correspondent>()) {
            (record.matchModeRaw, record.matchPattern) = ("any", "telekom magenta")
        }
        for record in try context.fetch(FetchDescriptor<DocumentType>()) {
            (record.matchModeRaw, record.matchPattern) = ("exact", "Rechnung Nr.")
        }
        for record in try context.fetch(FetchDescriptor<DokumentumCore.Tag>()) {
            (record.colorHex, record.matchModeRaw, record.matchPattern) = ("#AA00FF", "regex", "haus\\d+")
        }
        try context.save()
        return container
    }

    /// None is inserted, the document links the store's records, every field of those records is equal before and
    /// after (`RowState`), and the repair applies nothing.
    @Test func theExistingRecordsOfTheSameNameAreUsed() async throws {
        let folder = try await F.archive(Self.archive)
        let target = try Self.storeWithTheSameNames()
        let before = try F.rows(target)

        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.new == 1)
        #expect(Set(summary.used.map(\.store)) == [uuid(50), uuid(60), uuid(70)])
        #expect((summary.newTags, summary.newCorrespondents, summary.newDocumentTypes) == (1, 0, 0))
        #expect(report.end == .finished && report.imported == 1)
        #expect(
            report.used == [
                .init(kind: .tag, archive: uuid(30), store: uuid(70), name: "haus"),
                .init(kind: .correspondent, archive: uuid(10), store: uuid(50), name: "Telekom"),
                .init(kind: .documentType, archive: uuid(20), store: uuid(60), name: "Rechnung"),
            ])
        #expect((report.insertedTags, report.insertedCorrespondents, report.insertedDocumentTypes) == (1, 0, 0))
        #expect(report.saves == 2, "the one new tag, the document")
        #expect(report.droppedReferences == 0)

        let after = try F.snapshot(target)
        #expect(Set(after.metadata.map(\.instanceID)) == [uuid(50), uuid(60), uuid(70), uuid(31)])
        #expect(after.record(31)?.parentInstanceID == uuid(70), "the child hangs under the store's tag")
        let document = try #require(after.document(1))
        #expect(document.correspondent == uuid(50))
        #expect(document.documentType == uuid(60))
        #expect(document.tags == [uuid(70), uuid(31)])
        let rows = try F.rows(target)
        for key in before.keys { #expect(rows[key] == before[key], "\(key)") }

        let repair = try F.repair(target)
        #expect(repair.plan.isEmpty && repair.saves == 0, "\(repair.plan)")
    }

    /// Imported again after a P2 import: every document is present and every record present or matched again, so
    /// nothing is saved.
    @Test func aSecondImportAfterUsingExistingRecordsSavesNothing() async throws {
        let folder = try await F.archive(Self.archive)
        let target = try Self.storeWithTheSameNames()
        try await F.importing(folder, into: target)
        let before = try F.rows(target)
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.new == 0 && summary.present.count == 1 && summary.newTags == 0)
        #expect(report.saves == 0 && report.imported == 0)
        #expect(Set(report.used.map(\.store)) == [uuid(50), uuid(60), uuid(70)])
        #expect(try F.rows(target) == before)
    }

    /// An archive tombstone whose chain ends at a record that used the store's is not inserted; a document that names
    /// it links the store's record, and the repair (its revive rule armed) applies nothing. A tombstone whose chain
    /// ends at an inserted record is inserted as archived.
    @Test func aTombstoneOfAUsedRecordIsNotInserted() async throws {
        let folder = try await F.archive(
            RepairSnapshot(
                documents: [document(1, correspondent: 11)],
                metadata: [
                    correspondent(10, "Telekom"), correspondent(11, "T-Com", mergedInto: 10),
                    correspondent(12, "Post"), correspondent(13, "Bundespost", mergedInto: 12),
                ]))
        let target = try F.store(RepairSnapshot(metadata: [correspondent(50, "Telekom")]))
        let (_, report) = try await F.importing(folder, into: target)
        #expect(report.insertedCorrespondents == 2)
        #expect(report.used.map(\.archive) == [uuid(10)])

        let after = try F.snapshot(target)
        #expect(after.metadata.map(\.instanceID) == [uuid(12), uuid(13), uuid(50)])
        #expect(after.record(13)?.mergedIntoID == uuid(1012), "inserted as archived: a tombstone")
        #expect(after.record(13)?.mergedAt == at(0))
        #expect(after.document(1)?.correspondent == uuid(50))
        let repair = try F.repair(target)
        #expect(repair.plan.isEmpty && repair.saves == 0, "\(repair.plan)")
    }

    /// A corrupt archive (pklnx/dokumentum-legacy#289): a tag whose parent is a tombstone in a parent cycle, the tombstone's chain ending at a
    /// tag that used the store's. The tag is inserted under the store's tag, the parent the chain ends at; no tag
    /// is left without the parent it names.
    @Test func aTagUnderATombstoneInAParentCycleKeepsTheParentTheChainEndsAt() async throws {
        let folder = try await F.archive(
            RepairSnapshot(
                metadata: [
                    tag(1, "Haus"), tag(2, "Heim", created: 2, parent: 3, mergedInto: 1),
                    tag(3, "Strom", created: 3, parent: 2),
                ]))
        let target = try F.store(RepairSnapshot(metadata: [tag(50, "Haus")]))
        let (_, report) = try await F.importing(folder, into: target)
        #expect(report.end == .finished)
        #expect(report.insertedTags == 1)
        let after = try F.snapshot(target)
        #expect(Set(after.metadata.map(\.instanceID)) == [uuid(3), uuid(50)], "the tombstone is not inserted")
        #expect(after.record(3)?.parentInstanceID == uuid(50))
    }

    // MARK: Saved views

    /// A filter in a form `storedValue` does not write, with one tag chip.
    static func oddFilter(tag instance: Int) -> String {
        #"{ "v" : 1, "text" : "strom", "tokens" : [ {"kind":"tag","id":"\#(uuid(instance).uuidString.lowercased())"} ] }"#
    }

    /// What a stored filter means in `container` now, with only live records resolving.
    static func content(of filter: String, in container: ModelContainer) throws -> SavedViewRecord.Content {
        let live = try F.snapshot(container).metadata.filter(\.isLive)
        return SavedViewRecord.Content(SavedViewFilter(storedValue: filter)) { kind, id in
            live.contains { $0.kind == kind && $0.instanceID == id } ? id : nil
        }
    }

    /// Without a mapped chip the filter is written byte for byte; a chip that names a record which used the store's
    /// is rewritten, so the view resolves; two chips that end at one record become one; a filter this build cannot
    /// read stays byte for byte and is counted.
    @Test func savedViewFiltersAreRewrittenOnlyForUsedRecords() async throws {
        let source = try F.store(
            RepairSnapshot(metadata: [
                correspondent(10, "telekom"), tag(30, "Haus"), tag(31, "Strom", parent: 30), tag(32, "HAUS"),
            ]))
        let newer = #"{"text":"","tokens":[{"id":"\#(uuid(30).uuidString)","kind":"tag"}],"v":2}"#
        let mapped = try #require(SavedViewCriteria(text: "x", tokens: [.tag(uuid(30)), .correspondent(uuid(10))]))
        let twice = try #require(SavedViewCriteria(text: "", tokens: [.tag(uuid(30)), .inbox, .tag(uuid(32))]))
        let views: [(Int, String)] = [
            (1, Self.oddFilter(tag: 31)), (2, mapped.storedValue), (3, twice.storedValue), (4, newer),
        ]
        let context = ModelContext(source)
        for (instance, filter) in views {
            let view = SavedView(name: "View \(instance)", filter: filter, sortOrder: instance, createdAt: at(instance))
            view.instanceID = uuid(instance)
            context.insert(view)
        }
        try context.save()
        let folder = try await F.archive(of: source)

        let target = try Self.storeWithTheSameNames()
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.newSavedViews == 4)
        #expect(report.insertedSavedViews == 4)
        #expect(report.rewrittenSavedViews == 2)
        #expect(report.unrewrittenSavedViews == [.init(instanceID: uuid(4), name: "View 4")])

        let stored = Dictionary(
            uniqueKeysWithValues: try ModelContext(target).fetch(FetchDescriptor<SavedView>()).map {
                ($0.instanceID, $0.filter)
            })
        #expect(stored[uuid(1)] == Self.oddFilter(tag: 31), "no mapped chip: byte for byte")
        #expect(
            try Self.content(of: try #require(stored[uuid(1)]), in: target)
                == .search(
                    text: "strom", tokens: [.tag(uuid(31))]))
        let rewritten = try #require(
            SavedViewCriteria(text: "x", tokens: [.tag(uuid(70)), .correspondent(uuid(50))]))
        #expect(stored[uuid(2)] == rewritten.storedValue)
        #expect(
            try Self.content(of: try #require(stored[uuid(2)]), in: target)
                == .search(
                    text: "x", tokens: [.tag(uuid(70)), .correspondent(uuid(50))]), "the view resolves")
        #expect(stored[uuid(3)] == SavedViewCriteria(text: "", tokens: [.tag(uuid(70)), .inbox])?.storedValue)
        #expect(stored[uuid(4)] == newer)

        // A present view is skipped, also when its filter differs.
        let (again, repeated) = try await F.importing(folder, into: target)
        #expect(again.newSavedViews == 0 && repeated.insertedSavedViews == 0 && repeated.saves == 0)
    }

    /// The export after a P2 import differs from the archive exactly in the used records, the documents' references
    /// and the rewritten filters.
    @Test func theExportAfterUsingExistingRecordsDiffersOnlyThere() async throws {
        let source = try F.store(Self.archive)
        let context = ModelContext(source)
        let filter = try #require(SavedViewCriteria(text: "", tokens: [.tag(uuid(30))])).storedValue
        context.insert(SavedView(name: "Haus", filter: filter, sortOrder: 1, createdAt: at(1)))
        context.insert(SavedView(name: "Strom", filter: Self.oddFilter(tag: 31), sortOrder: 2, createdAt: at(2)))
        try context.save()
        let first = try await F.archive(of: source)
        let target = try Self.storeWithTheSameNames()
        try await F.importing(first, into: target)
        let second = try await F.archive(of: target)

        let documentPath = "documents/\(try F.folder(of: 1, in: first).lastPathComponent)/document.json"
        #expect(
            try F.differences(first, second) == [
                "tags.json", "correspondents.json", "document-types.json", "saved-views.json", documentPath,
            ])
        // The document: only its three references.
        let (old, new) = (
            try E.object(at: first.appending(path: documentPath)),
            try E.object(at: second.appending(path: documentPath))
        )
        let changed = Set(old.keys).union(new.keys).filter { key in
            !((old[key] as? NSObject)?.isEqual(new[key]) ?? false)
        }
        #expect(Set(changed) == ["correspondent", "documentType", "tags"])
        #expect(new["correspondent"] as? String == uuid(50).uuidString)
        #expect(new["documentType"] as? String == uuid(60).uuidString)
        #expect(new["tags"] as? [String] == [uuid(31).uuidString, uuid(70).uuidString])
        // The metadata files: the store's records in place of the archive's, and the child's parent.
        let tags = try E.array(at: second.appending(path: "tags.json"))
        #expect(tags.map { $0["instanceID"] as? String } == [uuid(31).uuidString, uuid(70).uuidString])
        #expect(tags[0]["parent"] as? String == uuid(70).uuidString)
        #expect(tags[1]["colorHex"] as? String == "#AA00FF" && tags[1]["name"] as? String == "haus")
        let correspondents = try E.array(at: second.appending(path: "correspondents.json"))
        #expect(correspondents.map { $0["instanceID"] as? String } == [uuid(50).uuidString])
        #expect(correspondents[0]["matchPattern"] as? String == "telekom magenta")
        let types = try E.array(at: second.appending(path: "document-types.json"))
        #expect(types.map { $0["instanceID"] as? String } == [uuid(60).uuidString])
        // The views: only the filter that named the used tag.
        let (oldViews, newViews) = (
            try E.array(at: first.appending(path: "saved-views.json")),
            try E.array(at: second.appending(path: "saved-views.json"))
        )
        #expect(newViews[0]["filter"] as? String == SavedViewCriteria(text: "", tokens: [.tag(uuid(70))])?.storedValue)
        #expect(newViews[1]["filter"] as? String == oldViews[1]["filter"] as? String)
        #expect(newViews.map { $0["instanceID"] as? String } == oldViews.map { $0["instanceID"] as? String })
    }

    // MARK: B1: presence is by instanceID, then by id (pklnx/dokumentum-legacy#381)

    /// Two documents of one `id`, each with its own PDF, its own text and one `contentHash`.
    static func twoCopies() async throws -> (folder: URL, pdfs: [UUID: Data], hash: String) {
        let source = try F.store(
            RepairSnapshot(
                documents: [document(1), document(2, id: 1001)],
                blobs: [
                    blob(.file, 40, documentID: 1, linkedTo: 1), blob(.file, 41, documentID: 1, linkedTo: 2),
                    blob(.text, 50, documentID: 1, linkedTo: 1), blob(.text, 51, documentID: 1, linkedTo: 2),
                ]))
        let pdfs = [uuid(40): TestPDF.make(pages: ["eins"]), uuid(41): TestPDF.make(pages: ["zwei", "drei"])]
        let context = ModelContext(source)
        for file in try context.fetch(FetchDescriptor<DocumentFile>()) { file.pdfData = pdfs[file.instanceID] }
        let hash = String(repeating: "ab", count: 32)
        for document in try context.fetch(FetchDescriptor<Document>()) { document.contentHash = hash }
        try context.save()
        return (try await F.archive(of: source), pdfs, hash)
    }

    /// T10: two archive documents of an `id` the store holds under another `instanceID` are both skipped and listed
    /// as present, counted as other copies; the store is unchanged.
    @Test func recordsSharingOnlyAnIDAreSkipped() async throws {
        let (folder, _, _) = try await Self.twoCopies()
        let target = try F.store(RepairSnapshot(documents: [document(9, id: 1001)]))
        let before = try F.snapshot(target)
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.new == 0 && summary.present.map(\.instanceID) == [uuid(1), uuid(2)])
        #expect(summary.anotherCopies == 2)
        #expect(report.imported == 0 && report.saves == 0 && report.anotherCopies == 2)
        #expect(report.present.map(\.instanceID) == [uuid(1), uuid(2)])
        #expect(try F.snapshot(target) == before)
    }

    /// T7: into a store without the `id`, the two documents of one `id` are both inserted, each with its own PDF, in
    /// **one save** (`saves == 1` pins one save per group), and the summary's "new" equals the report's "imported". The
    /// store's document 9 has their `contentHash` under another `id`: an equal hash under another `instanceID` is
    /// imported (P4). The hooks: `beforeDocument` once per member, `beforeSave` once, named by the first member.
    @Test func theDocumentsOfOneIDAreInsertedInOneSave() async throws {
        let (folder, pdfs, hash) = try await Self.twoCopies()
        let target = try F.store(RepairSnapshot(documents: [document(9)]))
        let targetContext = ModelContext(target)
        for document in try targetContext.fetch(FetchDescriptor<Document>()) { document.contentHash = hash }
        try targetContext.save()
        let calls = Mutex<[String]>([])
        let hooks = ArchiveImporter.Hooks(
            beforeDocument: { id in calls.withLock { $0.append("document \(id == uuid(1) ? 1 : 2)") } },
            beforeSave: { step in
                calls.withLock { $0.append(step == .document(uuid(1)) ? "save 1" : "save \(step)") }
            })
        let (summary, report) = try await F.importing(folder, into: target, hooks: hooks)
        #expect(summary.new == 2 && report.imported == summary.new)
        #expect(report.saves == 1, "one save for the group")
        #expect(calls.withLock { $0 } == ["document 1", "document 2", "save 1"])
        let imported = try ModelContext(target).fetch(FetchDescriptor<Document>())
        #expect(Set(imported.map(\.instanceID)) == [uuid(1), uuid(2), uuid(9)])
        #expect(imported.allSatisfy { $0.contentHash == hash })
        for document in imported where document.instanceID != uuid(9) {
            #expect(document.id == uuid(1001))
            let file = try #require(document.file)
            #expect(file.pdfData == pdfs[file.instanceID])
            #expect(file.instanceID == (document.instanceID == uuid(1) ? uuid(40) : uuid(41)))
            #expect(document.text?.instanceID == (document.instanceID == uuid(1) ? uuid(50) : uuid(51)))
            #expect(document.thumbnail?.imageData != nil)
        }
    }

    /// T14 (N1): a store row with the archive's `instanceID` under another `id` (a hand-edited archive can meet one)
    /// makes the document present; no second row of that `instanceID` is inserted.
    @Test func theInstanceIDIsPresentAlsoUnderAnotherID() async throws {
        let folder = try await F.archive(Self.archive)
        let target = try F.store(RepairSnapshot(documents: [document(1, id: 999)]))
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.new == 0 && summary.present.map(\.instanceID) == [uuid(1)])
        #expect(report.imported == 0 && report.present.map(\.instanceID) == [uuid(1)] && report.anotherCopies == 0)
        #expect(try F.snapshot(target).documents.map(\.id) == [uuid(999)])
    }

    /// Review N2 of pklnx/dokumentum-legacy#381: inside a group the second of two members with one file or text `instanceID` (no export
    /// writes that) is a conflict, as it is when the first was saved before it: the store never holds two blob records
    /// of one `instanceID` from one import. The check says so too.
    @Test(arguments: [BlobKind.file, .text])
    func twoMembersOfAGroupWithOneBlobInstanceAreOneInsertAndOneConflict(kind: BlobKind) async throws {
        let (folder, _, _) = try await Self.twoCopies()
        try F.edit(try F.folder(of: 2, in: folder).appending(path: "document.json")) { json in
            let key = kind == .file ? "file" : "text"
            var blob = json[key] as? [String: Any] ?? [:]
            blob["instanceID"] = uuid(kind == .file ? 40 : 50).uuidString
            json[key] = blob
        }
        let target = try F.store()
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.new == 1 && summary.conflicts.map(\.instanceID) == [uuid(2)])
        #expect(report.imported == 1 && report.conflicts.map(\.instanceID) == [uuid(2)])
        let after = try F.snapshot(target)
        #expect(after.documents.map(\.instanceID) == [uuid(1)])
        let blobs = after.blobs.filter { $0.kind == kind }.map(\.instanceID)
        #expect(blobs == [uuid(kind == .file ? 40 : 50)], "one record of the instanceID")
    }

    // MARK: B3: a document is one unit with its file and text

    /// A present document without a file gets none: nothing of the archive's unit is inserted.
    @Test func aPresentDocumentWithoutAFileGetsNone() async throws {
        let folder = try await F.archive(Self.archive)
        let target = try F.store(RepairSnapshot(documents: [document(1)]))
        let before = try F.snapshot(target)
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.present.map(\.instanceID) == [uuid(1)] && summary.new == 0)
        #expect(report.present.map(\.instanceID) == [uuid(1)] && report.imported == 0)
        let after = try F.snapshot(target)
        #expect(after.documents == before.documents, "no reference, no blob")
        #expect(after.blobs.isEmpty)
        #expect(try F.document(1, in: target).file == nil)
    }

    /// An absent document whose file or text record the store already has is listed as a conflict: not inserted, and
    /// the record stays unlinked.
    @Test(arguments: [BlobKind.file, .text])
    func anAbsentDocumentWhoseBlobExistsIsAConflict(kind: BlobKind) async throws {
        let folder = try await F.archive(Self.archive)
        let existing = blob(kind, kind == .file ? 40 : 41, documentID: 77)
        let target = try F.store(RepairSnapshot(blobs: [existing]))
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.conflicts.map(\.instanceID) == [uuid(1)] && summary.new == 0)
        #expect(report.conflicts.map(\.instanceID) == [uuid(1)] && report.imported == 0)
        #expect(report.conflicts.first?.title == "Document")
        let after = try F.snapshot(target)
        #expect(after.documents.isEmpty)
        #expect(after.blobs == [existing], "not linked, and no second record")
    }

    // MARK: Present rows

    /// A present document that differs from the archive (edited here, or in the Trash here) is skipped and listed,
    /// never overwritten (P1); the one trashed here while the archive's is not has a count of its own.
    @Test func presentDocumentsAreNeverUpdated() async throws {
        let folder = try await F.archive(
            RepairSnapshot(
                documents: [document(1, correspondent: 10), document(2), document(3)],
                metadata: [correspondent(10, "Telekom"), correspondent(11, "Post")]))
        let target = try F.store(
            RepairSnapshot(
                documents: [document(1, modified: 500, correspondent: 11), document(2)],
                metadata: [correspondent(10, "Telekom"), correspondent(11, "Post")]))
        let context = ModelContext(target)
        for document in try context.fetch(FetchDescriptor<Document>()) {
            if document.instanceID == uuid(1) { (document.title, document.notes) = ("Edited here", "mine") }
            if document.instanceID == uuid(2) { document.deletedAt = at(900) }
        }
        try context.save()
        let before = try F.rows(target)

        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.present.map(\.instanceID) == [uuid(1)])
        #expect(summary.presentInTrash.map(\.instanceID) == [uuid(2)])
        #expect(summary.new == 1)
        #expect(report.present.map(\.instanceID) == [uuid(1)])
        #expect(report.presentInTrash.map(\.instanceID) == [uuid(2)])
        #expect(report.imported == 1)
        let after = try F.rows(target)
        for key in before.keys { #expect(after[key] == before[key], "\(key)") }
        #expect(try F.document(1, in: target).title == "Edited here")
        #expect(try F.document(2, in: target).deletedAt == at(900))
    }

    /// A tombstone in the archive against the live record of that `instanceID` in the store, and the reverse: both
    /// are present, and neither row changes.
    @Test func aPresentRecordStaysLiveOrTombstoneAsTheStoreHasIt() async throws {
        let folder = try await F.archive(
            RepairSnapshot(metadata: [
                correspondent(10, "Alt", mergedInto: 11), correspondent(11, "Neu"), tag(30, "A"),
                tag(31, "B", mergedInto: 30),
            ]))
        let target = try F.store(
            RepairSnapshot(metadata: [
                correspondent(10, "Alt"), correspondent(11, "Neu", mergedInto: 10), tag(30, "A", mergedInto: 31),
                tag(31, "B"),
            ]))
        let before = try F.rows(target)
        let (_, report) = try await F.importing(folder, into: target)
        #expect(report.saves == 0 && report.insertedCorrespondents == 0 && report.insertedTags == 0)
        #expect(report.used.isEmpty)
        #expect(try F.rows(target) == before)
    }

    // MARK: Processing

    /// `processingStateRaw` is written as stored. A row that is not `done` carries this device's claim, a `done` row
    /// none; a document that is not `done` and has no text record is in the report (processing waits for one).
    @Test func rowsThatAreNotDoneCarryThisDevicesClaim() async throws {
        let states = ["pending", "processing", "classify", "failed", "done", "future-state"]
        let source = try F.store(
            RepairSnapshot(
                documents: states.indices.map { document($0 + 1) } + [document(9)],
                blobs: states.indices.map { blob(.text, 40 + $0, documentID: $0 + 1, linkedTo: $0 + 1) }))
        let context = ModelContext(source)
        for document in try context.fetch(FetchDescriptor<Document>()) {
            let index = try #require((1...9).first { uuid($0) == document.instanceID })
            document.processingStateRaw = index == 9 ? "pending" : states[index - 1]
            (document.processingDeviceID, document.processingClaimedAt) = ("DEVICE-OLD", at(3))
        }
        try context.save()
        let folder = try await F.archive(of: source)

        let target = try F.store()
        let (_, report) = try await F.importing(folder, into: target)
        #expect(report.imported == 7)
        #expect(report.waitingWithoutText.map(\.instanceID) == [uuid(9)])
        for (offset, state) in states.enumerated() {
            let document = try F.document(offset + 1, in: target)
            #expect(document.processingStateRaw == state)
            #expect(document.processingDeviceID == (state == "done" ? "" : F.device), "\(state)")
            #expect(document.processingClaimedAt == (state == "done" ? nil : F.importedAt), "\(state)")
        }
        #expect(try F.document(9, in: target).processingDeviceID == F.device)
    }

    // MARK: Blobs

    /// `file` without `document.pdf` (a file record whose data had not arrived when it was exported): the document is
    /// inserted without a file record and listed. `text` without `text.txt` is an empty text; `text` `null` no record.
    @Test func aFileRecordWithoutPDFIsImportedWithoutAFile() async throws {
        let source = try F.store(
            RepairSnapshot(
                documents: [document(1), document(2)],
                blobs: [blob(.file, 40, documentID: 1, linkedTo: 1), blob(.text, 41, documentID: 1, linkedTo: 1)]))
        let context = ModelContext(source)
        for file in try context.fetch(FetchDescriptor<DocumentFile>()) { file.pdfData = nil }
        for text in try context.fetch(FetchDescriptor<DocumentText>()) { text.extractedText = "" }
        try context.save()
        let folder = try await F.archive(of: source)

        let target = try F.store()
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.new == 2 && summary.damaged.isEmpty)
        #expect(report.imported == 2)
        #expect(report.withoutPDF.map(\.instanceID) == [uuid(1)])
        let first = try F.document(1, in: target)
        #expect(first.file == nil && first.thumbnail == nil)
        #expect(first.text?.instanceID == uuid(41) && first.text?.extractedText == "")
        #expect(first.text?.createdAt == at(41))
        let second = try F.document(2, in: target)
        #expect(second.file == nil && second.text == nil)
        #expect(try ModelContext(target).fetchCount(FetchDescriptor<DocumentFile>()) == 0)
    }

    // MARK: Validation

    /// Three documents with real PDFs and texts.
    static func threeDocuments() async throws -> URL {
        let source = try F.store(
            RepairSnapshot(
                documents: [document(1), document(2), document(3)],
                blobs: (1...3).flatMap {
                    [
                        blob(.file, 40 + $0, documentID: $0, linkedTo: $0),
                        blob(.text, 50 + $0, documentID: $0, linkedTo: $0),
                    ]
                }))
        let context = ModelContext(source)
        for file in try context.fetch(FetchDescriptor<DocumentFile>()) {
            file.pdfData = TestPDF.make(pages: ["Brief \(file.instanceID.uuidString.suffix(2))"])
        }
        try context.save()
        return try await F.archive(of: source)
    }

    /// A damaged document is listed with its reason and never inserted; the rest is imported (P3).
    @Test(arguments: [ArchiveIntegrity.Damage.checksum, .byteCount, .missingPDF, .unreadableText])
    func aDamagedDocumentIsListedAndTheRestImported(damage: ArchiveIntegrity.Damage) async throws {
        let folder = try await Self.threeDocuments()
        let pdf = try F.folder(of: 2, in: folder).appending(path: "document.pdf")
        var bytes = try Data(contentsOf: pdf)
        switch damage {
        case .checksum:
            bytes[bytes.count / 2] ^= 0xFF
            try bytes.write(to: pdf)
        case .byteCount:
            bytes.append(0x0A)
            try bytes.write(to: pdf)
        case .missingPDF:
            try FileManager.default.moveItem(at: pdf, to: pdf.deletingLastPathComponent().appending(path: "x.pdf"))
        default:
            try Data([0xFF, 0xFE, 0xFD]).write(to: pdf.deletingLastPathComponent().appending(path: "text.txt"))
        }
        let target = try F.store()
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.damaged.map(\.reason) == [damage])
        #expect(summary.damaged.map(\.item.instanceID) == [uuid(2)])
        #expect(summary.new == 2)
        #expect(report.end == .finished)
        #expect(report.damaged.map(\.reason) == [damage])
        #expect(report.imported == 2)
        let after = try F.snapshot(target)
        #expect(after.documents.map(\.instanceID) == [uuid(1), uuid(3)])
        #expect(
            Set(after.blobs.filter { $0.kind != .thumbnail }.map(\.instanceID)) == [
                uuid(41), uuid(51), uuid(43), uuid(53),
            ])
    }

    /// The hashes are checked again on the bytes the write inserts: a PDF that changes after the check is not
    /// inserted.
    @Test func thePDFIsCheckedAgainWhenItIsInserted() async throws {
        let folder = try await Self.threeDocuments()
        let target = try F.store()
        let importer = F.importer(target)
        let check = try await importer.check(folder)
        #expect(check.summary.new == 3 && check.summary.damaged.isEmpty)
        let pdf = try F.folder(of: 3, in: folder).appending(path: "document.pdf")
        var bytes = try Data(contentsOf: pdf)
        bytes[10] ^= 0x01
        try bytes.write(to: pdf)
        let report = await importer.run(check)
        #expect(report.damaged.map(\.item.instanceID) == [uuid(3)])
        #expect(report.damaged.map(\.reason) == [.checksum])
        #expect(report.imported == 2)
        #expect(try F.snapshot(target).documents.map(\.instanceID) == [uuid(1), uuid(2)])
    }

    /// A document that names a tag the folder does not have: the check reports the reference, and the document is
    /// imported without it. Nothing was dropped at the write: the reference never resolved.
    @Test func anUnresolvedReferenceIsReportedAndTheDocumentImportedWithoutIt() async throws {
        let folder = try await F.archive(Self.archive)
        try F.edit(try F.folder(of: 1, in: folder).appending(path: "document.json")) {
            $0["tags"] = [uuid(30).uuidString, uuid(999).uuidString]
        }
        let target = try F.store()
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.unresolved == [.tag(document: uuid(1), target: uuid(999))])
        #expect(summary.new == 1 && summary.damaged.isEmpty)
        #expect(report.end == .finished && report.imported == 1)
        #expect(report.droppedReferences == 0)
        let document = try #require(try F.snapshot(target).document(1))
        #expect(document.tags == [uuid(30)])
        #expect(document.correspondent == uuid(10) && document.documentType == uuid(20))
    }

    /// Counts of the manifest that the folder does not hold are reported; what is there is imported.
    @Test func wrongCountsAreReported() async throws {
        let folder = try await Self.threeDocuments()
        try FileManager.default.moveItem(
            at: try F.folder(of: 2, in: folder), to: folder.deletingLastPathComponent().appending(path: "moved away"))
        let target = try F.store()
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.countMismatches == [.init(kind: .documents, manifest: 3, found: 2)])
        #expect(summary.new == 2 && report.imported == 2)
    }

    /// A folder that is not imported at all: the check throws, and nothing is written.
    @Test func foldersThatAreNotImportedAreRefused() async throws {
        let target = try F.store()
        let importer = F.importer(target)
        func manifest(_ folder: URL, _ change: (inout [String: Any]) -> Void) throws {
            try F.edit(folder.appending(path: "manifest.json"), change)
        }

        let partial = try await Self.threeDocuments()
        let renamed = partial.deletingLastPathComponent().appending(path: partial.lastPathComponent + ".partial")
        try FileManager.default.moveItem(at: partial, to: renamed)
        await #expect(throws: ArchiveIntegrity.Refusal.incomplete) { _ = try await importer.check(renamed) }

        let stopped = try await Self.threeDocuments()
        try manifest(stopped) { $0["complete"] = false }
        await #expect(throws: ArchiveIntegrity.Refusal.incomplete) { _ = try await importer.check(stopped) }

        let noManifest = try await Self.threeDocuments()
        try FileManager.default.moveItem(
            at: noManifest.appending(path: "manifest.json"),
            to: noManifest.deletingLastPathComponent().appending(path: "manifest.json"))
        await #expect(throws: ArchiveIntegrity.Refusal.notAnArchive) { _ = try await importer.check(noManifest) }
        await #expect(throws: ArchiveIntegrity.Refusal.notAnArchive, "a folder inside an archive") {
            _ = try await importer.check(noManifest.appending(path: "documents"))
        }

        let other = try await Self.threeDocuments()
        try manifest(other) { $0["format"] = "paperless-export" }
        await #expect(throws: ArchiveIntegrity.Refusal.notAnArchive) { _ = try await importer.check(other) }

        let newer = try await Self.threeDocuments()
        try manifest(newer) { $0["version"] = "2.0" }
        await #expect(throws: ArchiveIntegrity.Refusal.newerVersion("2.0")) { _ = try await importer.check(newer) }

        let broken = try await Self.threeDocuments()
        try Data("[".utf8).write(to: broken.appending(path: "tags.json"))
        await #expect(throws: ArchiveIntegrity.Refusal.unreadable("tags.json")) { _ = try await importer.check(broken) }

        #expect(try F.snapshot(target) == RepairSnapshot())
    }

    /// A later 1.x with keys this build does not know is imported.
    @Test func aLaterMinorVersionWithUnknownKeysIsImported() async throws {
        let folder = try await Self.threeDocuments()
        try F.edit(folder.appending(path: "manifest.json")) {
            $0["version"] = "1.7"
            $0["retention"] = ["days": 30]
        }
        try F.edit(try F.folder(of: 1, in: folder).appending(path: "document.json")) { $0["rating"] = 5 }
        let target = try F.store()
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.new == 3 && report.imported == 3 && report.end == .finished)
    }

    /// Of two document folders with one `instanceID` (no export writes that), the first is the unit and the second is
    /// listed.
    @Test func aSecondFolderOfAnInstanceIDIsListed() async throws {
        let folder = try await Self.threeDocuments()
        let second = try F.folder(of: 2, in: folder)
        try F.edit(second.appending(path: "document.json")) { $0["instanceID"] = uuid(1).uuidString }
        let target = try F.store()
        let (summary, report) = try await F.importing(folder, into: target)
        #expect(summary.duplicateInstances == [.init(entity: .document, instanceID: uuid(1))])
        #expect(summary.duplicates.count == 1 && summary.new == 2)
        #expect(report.duplicates.count == 1 && report.imported == 2)
        #expect(try F.snapshot(target).documents.map(\.instanceID) == [uuid(1), uuid(3)])
    }
}

/// The import's gate (pklnx/dokumentum-legacy#268, P8): blocked on a CloudKit store until a CloudKit import of this store succeeded in this
/// session; no gate on a local store. The app applies it (part 2); Core decides it.
@MainActor
struct ArchiveImportGateTests {
    /// The whole table: choice × opened store × the scheduler's flag.
    @Test func theWholeTable() {
        let choices: [StoreChoice] = [.inMemory(seed: false), .inMemory(seed: true), .cloudKit, .local]
        let opened: [ArchiveStore.OpenedStore] = [.inMemory, .sampleData, .cloudKit, .local, .localFallback]
        for choice in choices {
            for store in opened {
                for flag in [false, true] {
                    let gate = ArchiveImportGate.decide(choice: choice, opened: store, hasCompletedImport: flag)
                    let expected: ArchiveImportGate =
                        switch (choice, store) {
                        case (.cloudKit, .cloudKit): flag ? .open : .blocked
                        case (.cloudKit, _), (.local, .cloudKit): .blocked
                        default: .open
                        }
                    #expect(gate == expected, "\(choice) opened \(store.rawValue), import \(flag)")
                }
            }
        }
    }

    private func scheduler(storeIdentifier: String?) throws -> (
        scheduler: RepairScheduler, imports: AsyncStream<CloudImportEvent>.Continuation, handled: TestSignal
    ) {
        let container = try TestSupport.makeContainer()
        let observer = StoreChangeObserver(
            container: container, center: NotificationCenter(), sleep: ManualDebounce().sleep)
        let (events, imports) = AsyncStream<CloudImportEvent>.makeStream()
        let scheduler = RepairScheduler(
            runner: RepairSchedulerTests.StubRunner(), observer: observer, storeIdentifier: storeIdentifier,
            importEvents: events, dedupe: .none)
        let handled = TestSignal()
        scheduler.didHandleImport = { _ in handled.fire() }
        scheduler.start()
        return (scheduler, imports, handled)
    }

    private func gate(_ scheduler: RepairScheduler, opened: ArchiveStore.OpenedStore = .cloudKit) -> ArchiveImportGate {
        ArchiveImportGate.decide(
            choice: .cloudKit, opened: opened, hasCompletedImport: scheduler.hasCompletedImport)
    }

    /// Closed without an import event, and after a failed one or one of another store; open after a successful
    /// import of this store.
    @Test func itOpensAfterASuccessfulImportOfThisStore() async throws {
        let (scheduler, imports, handled) = try scheduler(storeIdentifier: "store-A")
        defer { scheduler.stop() }
        #expect(gate(scheduler) == .blocked)
        imports.yield(CloudImportEvent(succeeded: false, storeIdentifier: "store-A"))
        await handled.wait(for: 1)
        #expect(gate(scheduler) == .blocked)
        imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: "store-B"))
        await handled.wait(for: 2)
        #expect(gate(scheduler) == .blocked)
        imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: "store-A"))
        await handled.wait(for: 3)
        #expect(gate(scheduler) == .open)
        // A CloudKit choice that opened locally stays blocked whatever the flag says; a local store has no gate.
        #expect(gate(scheduler, opened: .local) == .blocked)
        #expect(ArchiveImportGate.decide(choice: .local, opened: .local, hasCompletedImport: false) == .open)
    }

    /// Without a store identifier the scheduler counts no import, so the gate stays closed for the launch.
    @Test func withoutAStoreIdentifierItNeverOpens() async throws {
        let (scheduler, imports, handled) = try scheduler(storeIdentifier: nil)
        defer { scheduler.stop() }
        imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: ""))
        imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: "store-A"))
        await handled.wait(for: 2)
        #expect(gate(scheduler) == .blocked)
    }
}
