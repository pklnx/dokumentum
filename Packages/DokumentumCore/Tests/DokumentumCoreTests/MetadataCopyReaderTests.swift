import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The readers and the user's writers meet the **pick** of tags, correspondents and document types sharing an
/// `instanceID` (pklnx/dokumentum-legacy#331, tests 7, 8, 11 and 12): the sidebar, the document rows, the search's and Spotlight's metadata, the
/// saved views' chips, the editor, the exporter and the importer. Every case runs in both insertion orders
/// (`CopyTokens.picked`); the copies differ in name (and a tag in its parent), so a site that meets the hidden copy
/// names it.
@MainActor
struct MetadataCopyReaderTests {
    /// The copies of one kind: the shared `instanceID`, the pick's and the hidden copy's row `id`.
    struct Pair {
        var instanceID: UUID
        var pick: UUID
        var hidden: UUID
    }

    /// A tag, a correspondent and a type with two copies each, the hidden copy renamed to "<name> versteckt"; the tag's
    /// pick under "Energie", its hidden copy under "Andere". One document links every hidden copy, one every pick.
    struct Library {
        var store: ProcessingStore
        var tag: Pair
        var correspondent: Pair
        var type: Pair
        var energie: UUID
        var andere: UUID
        var onHidden: UUID
        var onPick: UUID
    }

    static func library(_ tokens: CopyTokens) throws -> Library {
        let store = try ProcessingStore()
        func pair(_ kind: MetadataKind, _ name: String) throws -> Pair {
            let copies = try store.insertCopies(kind, name, tokens: tokens)
            let (pick, hidden) = ProcessingStore.pickAndHidden(copies, tokens)
            try store.renameRow(kind, row: hidden, to: "\(name) versteckt")
            return Pair(instanceID: copies.instanceID, pick: pick, hidden: hidden)
        }
        let tag = try pair(.tag, "Strom")
        let correspondent = try pair(.correspondent, "Stadtwerke")
        let type = try pair(.documentType, "Rechnung")
        let energie = try store.insertMetadata(.tag, "Energie")
        let andere = try store.insertMetadata(.tag, "Andere")
        let context = ModelContext(store.container)
        let tags = try context.fetch(FetchDescriptor<DokumentumCore.Tag>())
        let parent = { (id: UUID) in tags.first { $0.instanceID == id } }
        tags.first { $0.id == tag.pick }?.parent = parent(energie)
        tags.first { $0.id == tag.hidden }?.parent = parent(andere)
        try context.save()
        let onHidden = try store.insert(title: "On the hidden copies", stateRaw: "done")
        let onPick = try store.insert(title: "On the picks", stateRaw: "done")
        for (document, row) in [(onHidden, \Pair.hidden), (onPick, \Pair.pick)] {
            try store.linkCopy(document, .tag, row: tag[keyPath: row])
            try store.linkCopy(document, .correspondent, row: correspondent[keyPath: row])
            try store.linkCopy(document, .documentType, row: type[keyPath: row])
        }
        return Library(
            store: store, tag: tag, correspondent: correspondent, type: type, energie: energie, andere: andere,
            onHidden: onHidden, onPick: onPick)
    }

    // MARK: 7. The readers

    /// Test 7: the sidebar lists one entry per `instanceID` with the pick's name and parent; both documents' rows, the
    /// search's fields, Spotlight's metadata and a saved view's chip name the pick, in both insertion orders
    /// (counter-proof: `StoreLibrarySource.metadata` without the collapse lists the tag twice and names the first
    /// fetched in one order).
    @Test(arguments: CopyTokens.picked)
    func everyReaderNamesThePick(tokens: CopyTokens) throws {
        let library = try Self.library(tokens)
        defer { library.store.remove() }
        let viewID = try Self.insertView(chip: library.tag.instanceID, in: library.store)
        let context = ModelContext(library.store.container)

        let snapshot = try StoreLibrarySource.read(in: context, includingSavedViews: true)

        let tags = snapshot.tags.filter { $0.instanceID == library.tag.instanceID }
        #expect(tags.map(\.name) == ["Strom"], "\(tags)")
        #expect(tags.first?.parentInstanceID == library.energie)
        let correspondents = snapshot.correspondents.filter { $0.instanceID == library.correspondent.instanceID }
        #expect(correspondents.map(\.name) == ["Stadtwerke"])
        let types = snapshot.documentTypes.filter { $0.instanceID == library.type.instanceID }
        #expect(types.map(\.name) == ["Rechnung"])
        let search = try SearchStoreReader.metadata(in: ModelContext(library.store.container))
        let spotlight = try SpotlightStoreReader.documents(in: ModelContext(library.store.container))
        for document in [library.onHidden, library.onPick] {
            let row = try #require(snapshot.documents.first { $0.instanceID == document })
            #expect(row.correspondent?.name == "Stadtwerke")
            #expect(row.documentType?.name == "Rechnung")
            #expect(row.tagIDs == [library.tag.instanceID])
            let fields = try #require(search[document])
            #expect(fields.correspondent == "Stadtwerke" && fields.documentType == "Rechnung")
            #expect(fields.tagPaths == ["Energie" + TagTree.separator + "Strom"], "\(fields.tagPaths)")
            let item = try #require(spotlight[document])
            #expect(item.correspondent == "Stadtwerke" && item.documentType == "Rechnung")
            #expect(item.tagPaths == ["Energie" + TagTree.separator + "Strom"])
        }
        let view = try #require(snapshot.savedViews.first { $0.instanceID == viewID })
        #expect(view.content == .search(text: "", tokens: [.tag(library.tag.instanceID)]))
    }

    /// N2: the tag's pick is merged into "Ziel", and its hidden copy is live: every reader treats the record as a
    /// tombstone, in both insertion orders. The sidebar lists no entry for it, the documents and the saved view's chip
    /// resolve to "Ziel" (counter-proof: the old `MetadataSnapshot` per row keeps the first fetched copy; in the order
    /// where the live hidden copy is first, the sidebar lists it and the chip stays on it).
    @Test(arguments: CopyTokens.picked)
    func aTombstonePickIsATombstoneForEveryReader(tokens: CopyTokens) throws {
        let library = try Self.library(tokens)
        defer { library.store.remove() }
        let target = try library.store.insertMetadata(.tag, "Ziel")
        try library.store.mergeCopy(.tag, row: library.tag.pick, into: target)
        let viewID = try Self.insertView(chip: library.tag.instanceID, in: library.store)

        let snapshot = try StoreLibrarySource.read(in: ModelContext(library.store.container), includingSavedViews: true)

        #expect(!snapshot.tags.contains { $0.instanceID == library.tag.instanceID }, "\(snapshot.tags)")
        for document in [library.onHidden, library.onPick] {
            let row = try #require(snapshot.documents.first { $0.instanceID == document })
            #expect(row.tagIDs == [target], "\(row.tagIDs)")
        }
        let view = try #require(snapshot.savedViews.first { $0.instanceID == viewID })
        #expect(view.content == .search(text: "", tokens: [.tag(target)]))
    }

    /// A saved view with one tag chip; its `instanceID`.
    static func insertView(chip: UUID, in store: ProcessingStore) throws -> UUID {
        let context = ModelContext(store.container)
        let filter = try #require(SavedViewCriteria(text: "", tokens: [.tag(chip)])).storedValue
        let view = SavedView(name: "Strom", filter: filter, sortOrder: 0)
        context.insert(view)
        try context.save()
        return view.instanceID
    }

    // MARK: 8. The editor

    /// Test 8: adding the tag, setting the correspondent and the type link the pick in both insertion orders;
    /// `createMetadata` with the pick's name returns its `instanceID` (counter-proof: the old `fetchLimit` 1 links the
    /// first fetched copy in one order).
    @Test(arguments: CopyTokens.picked)
    func theEditorLinksThePick(tokens: CopyTokens) throws {
        let library = try Self.library(tokens)
        defer { library.store.remove() }
        let document = try library.store.insert(title: "Edited", stateRaw: "done")
        let context = ModelContext(library.store.container)
        let editor = DocumentEditor(context: context, now: { processingStart })

        #expect(try editor.apply(.tag(library.tag.instanceID, true), to: document) == .saved)
        #expect(try editor.apply(.correspondent(library.correspondent.instanceID), to: document) == .saved)
        #expect(try editor.apply(.documentType(library.type.instanceID), to: document) == .saved)

        #expect(try library.store.linkedRows(document, .tag) == [library.tag.pick])
        #expect(try library.store.linkedRows(document, .correspondent) == [library.correspondent.pick])
        #expect(try library.store.linkedRows(document, .documentType) == [library.type.pick])
        #expect(try editor.createMetadata(kind: .correspondent, name: "Stadtwerke") == library.correspondent.instanceID)
        #expect(try editor.createMetadata(kind: .documentType, name: "Rechnung") == library.type.instanceID)
        #expect(try library.store.correspondents().count == 2, "nothing new")
    }

    /// Test 8, N2: with a tombstone pick and a live hidden copy, the editor links nothing (`.noMetadata`), and
    /// `createMetadata` with the hidden copy's name makes a new record, as the sidebar offers none (counter-proof: the
    /// old `mergedIntoID == nil` predicate with `fetchLimit` 1 links the live hidden copy).
    @Test(arguments: CopyTokens.picked)
    func theEditorLinksNoTombstonePick(tokens: CopyTokens) throws {
        let library = try Self.library(tokens)
        defer { library.store.remove() }
        let target = try library.store.insertMetadata(.correspondent, "Ziel")
        try library.store.mergeCopy(.correspondent, row: library.correspondent.pick, into: target)
        try library.store.mergeCopy(.tag, row: library.tag.pick, into: library.energie)
        let document = try library.store.insert(title: "Edited", stateRaw: "done")
        let editor = DocumentEditor(context: ModelContext(library.store.container), now: { processingStart })

        #expect(try editor.apply(.tag(library.tag.instanceID, true), to: document) == .noMetadata)
        #expect(try editor.apply(.correspondent(library.correspondent.instanceID), to: document) == .noMetadata)
        #expect(try library.store.linkedRows(document, .tag).isEmpty)
        let created = try editor.createMetadata(kind: .correspondent, name: "Stadtwerke versteckt")
        #expect(created != library.correspondent.instanceID)
    }

    /// Test 8, N2 (B2 of the second review of PR pklnx/dokumentum-legacy#454): the tag's pick is merged into "Ziel", and its hidden copy is
    /// live. The library shows "Ziel" on both documents, so removing "Ziel" saves and unlinks the copy on each, the
    /// one that links the live hidden copy too, in both insertion orders; both copies stay rows (counter-proof:
    /// deciding the tombstones in `tagsShownAs` by the linked row's `isLive` returns `.unchanged` for the document on
    /// the hidden copy).
    @Test(arguments: CopyTokens.picked)
    func removingTheTagShownForATombstonePickUnlinksEveryCopy(tokens: CopyTokens) throws {
        let library = try Self.library(tokens)
        defer { library.store.remove() }
        let target = try library.store.insertMetadata(.tag, "Ziel")
        try library.store.mergeCopy(.tag, row: library.tag.pick, into: target)
        let editor = DocumentEditor(context: ModelContext(library.store.container), now: { processingStart })

        for document in [library.onHidden, library.onPick] {
            #expect(try editor.apply(.tag(target, false), to: document) == .saved, "\(document)")
            #expect(try library.store.linkedRows(document, .tag).isEmpty, "\(document)")
        }
        let rows = try ModelContext(library.store.container).fetch(FetchDescriptor<DokumentumCore.Tag>())
        #expect(rows.filter { $0.instanceID == library.tag.instanceID }.count == 2, "no copy deleted")
    }

    // MARK: 11. The exporter

    /// Test 11: copies that differ in name export the pick's record, and both insertion orders give identical folder
    /// bytes (`archive-format.md`, "Copies"; counter-proof: `oldestPerInstance` for tags, correspondents and types,
    /// on a tie the first fetched, gives different bytes in one order).
    @Test func bothInsertionOrdersExportTheSameBytes() async throws {
        var folders: [[String: Data]] = []
        for tokens in CopyTokens.picked {
            let container = try TestSupport.makeContainer()
            let context = ModelContext(container)
            let created = Date(timeIntervalSince1970: 1_700_000_000)
            let instance = (tag: uuid(331), correspondent: uuid(332), type: uuid(333))
            // The pick (smaller token) is "Pick" in both orders; the rows are inserted in `tokens`' order.
            let order: [(name: String, token: UUID)] =
                tokens == .pickFirst
                ? [("Pick", CopyTokens.smaller), ("Hidden", CopyTokens.larger)]
                : [("Hidden", CopyTokens.larger), ("Pick", CopyTokens.smaller)]
            for (name, token) in order {
                // Importer copies share their `id`.
                let tag = DokumentumCore.Tag(name: name, createdAt: created)
                (tag.id, tag.instanceID, tag.tiebreaker) = (uuid(400), instance.tag, token)
                let correspondent = Correspondent(name: name, createdAt: created)
                (correspondent.id, correspondent.instanceID, correspondent.tiebreaker) =
                    (uuid(410), instance.correspondent, token)
                let type = DocumentType(name: name, createdAt: created)
                (type.id, type.instanceID, type.tiebreaker) = (uuid(420), instance.type, token)
                for model in [tag, correspondent, type] as [any PersistentModel] { context.insert(model) }
                try context.save()
            }
            let report = try await ArchiveExportFixtures.export(container).report
            var files = try ArchiveImportFixtures.files(in: report.folder)
            files["manifest.json"] = nil
            for file in ["tags.json", "correspondents.json", "document-types.json"] {
                let entries = try ArchiveExportFixtures.array(at: report.folder.appending(path: file))
                #expect(entries.map { $0["name"] as? String } == ["Pick"], "\(tokens) \(file)")
            }
            folders.append(files)
        }
        #expect(folders[0] == folders[1], "\(Set(folders[0].keys).symmetricDifference(folders[1].keys))")
        for (path, data) in folders[0] where folders[1][path] != data { Issue.record("differs: \(path)") }
    }

    // MARK: 12. The importer

    /// Test 12: an archive document that names a present `instanceID` with two copies links the pick, in both
    /// insertion orders (counter-proof: the old `first` links the first fetched copy in one order).
    @Test(arguments: CopyTokens.picked)
    func anImportedDocumentLinksThePick(tokens: CopyTokens) async throws {
        let library = try Self.library(tokens)
        defer { library.store.remove() }
        let source = try TestSupport.makeContainer()
        let context = ModelContext(source)
        let tag = DokumentumCore.Tag(name: "Strom", createdAt: processingStart)
        tag.instanceID = library.tag.instanceID
        let correspondent = Correspondent(name: "Stadtwerke", createdAt: processingStart)
        correspondent.instanceID = library.correspondent.instanceID
        let type = DocumentType(name: "Rechnung", createdAt: processingStart)
        type.instanceID = library.type.instanceID
        let document = Document(title: "Imported", createdAt: processingStart)
        (document.tags, document.correspondent, document.documentType) = ([tag], correspondent, type)
        for model in [tag, correspondent, type, document] as [any PersistentModel] { context.insert(model) }
        try context.save()
        let folder = try await ArchiveImportFixtures.archive(of: source)

        let (_, report) = try await ArchiveImportFixtures.importing(folder, into: library.store.container)

        #expect(report.end == .finished && report.imported == 1, "\(report)")
        #expect(try library.store.linkedRows(document.instanceID, .tag) == [library.tag.pick])
        #expect(try library.store.linkedRows(document.instanceID, .correspondent) == [library.correspondent.pick])
        #expect(try library.store.linkedRows(document.instanceID, .documentType) == [library.type.pick])
    }
}
