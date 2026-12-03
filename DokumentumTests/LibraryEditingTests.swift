import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// Editing from the info panel (plan of pklnx/dokumentum-legacy#3, part 3): `LibraryModel` hands each edit to the store's
/// `DocumentEditor` and shows the result at once. In-memory stores only.
@MainActor
struct LibraryEditingTests {
    private func makeModel() throws -> (LibraryModel, ModelContainer) {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        let model = LibraryModel(source: StoreLibrarySource(container: container))
        return (model, container)
    }

    private static let electricityBill = FixtureCatalog.documentID(1)
    private static let medicalInvoice = FixtureCatalog.documentID(2)

    @Test func anEditShowsInTheListAtOnce() throws {
        let (model, _) = try makeModel()
        model.selectedDocumentID = Self.electricityBill
        #expect(model.selectedDocument?.title == "Electricity bill October")

        #expect(model.edit(.title("Electricity bill November"), of: Self.electricityBill) == .saved)
        #expect(model.selectedDocument?.title == "Electricity bill November")
        let musterbank = FixtureCatalog.musterbank
        #expect(model.edit(.correspondent(musterbank.instanceID), of: Self.electricityBill) == .saved)
        #expect(model.selectedDocument?.correspondent == musterbank)
        #expect(model.edit(.tag(FixtureCatalog.important.instanceID, true), of: Self.electricityBill) == .saved)
        #expect(model.selectedDocument?.tagIDs == [FixtureCatalog.tax.instanceID, FixtureCatalog.important.instanceID])

        // Out of the Inbox: the Inbox list no longer has it.
        #expect(model.edit(.inbox(false), of: Self.electricityBill) == .saved)
        #expect(!model.documents.contains { $0.instanceID == Self.electricityBill })
        model.selection = .all
        #expect(model.documents.first { $0.instanceID == Self.electricityBill }?.isInbox == false)
    }

    /// Switching "In Inbox" off in the Inbox takes the document out of the list; the selection clears, and the
    /// info panel closes with it instead of showing "No document selected" (reviews of pklnx/dokumentum-legacy#57).
    @Test func theInfoPanelClosesWhenTheSelectionClears() throws {
        let (model, _) = try makeModel()
        model.selectedDocumentID = Self.electricityBill
        model.isInfoPresented = true
        #expect(model.edit(.inbox(false), of: Self.electricityBill) == .saved)
        #expect(model.selectedDocumentID == nil)
        #expect(!model.isInfoPresented)

        // Another document keeps the panel open; going back (iPhone) closes it.
        model.selectedDocumentID = FixtureCatalog.documentID(2)
        model.isInfoPresented = true
        model.selectedDocumentID = FixtureCatalog.documentID(5)
        #expect(model.isInfoPresented)
        model.selectedDocumentID = nil
        #expect(!model.isInfoPresented)
    }

    @Test func aNewCorrespondentIsCreatedOnceAndSet() throws {
        let (model, container) = try makeModel()
        let before = try container.mainContext.fetchCount(FetchDescriptor<Correspondent>())

        #expect(model.assignMetadata(.correspondent, named: " Neue GmbH ", to: Self.electricityBill) == .saved)
        let created = try #require(model.snapshot.correspondents.first { $0.name == "Neue GmbH" })
        model.selection = .all
        #expect(model.documents.first { $0.instanceID == Self.electricityBill }?.correspondent == created)

        // The same name on another document reuses it.
        let medical = FixtureCatalog.documentID(2)
        #expect(model.assignMetadata(.correspondent, named: "neue gmbh", to: medical) == .saved)
        #expect(model.documents.first { $0.instanceID == medical }?.correspondent == created)
        #expect(try container.mainContext.fetchCount(FetchDescriptor<Correspondent>()) == before + 1)

        // An empty name does nothing.
        #expect(model.assignMetadata(.tag, named: "  ", to: medical) == nil)
        #expect(model.tree.tags.count == FixtureCatalog.tags.count)
    }

    @Test func aNewTagIsTopLevelAndAdded() throws {
        let (model, _) = try makeModel()
        // "golf" at the top level is not Auto › Golf.
        #expect(model.assignMetadata(.tag, named: "golf", to: Self.electricityBill) == .saved)
        let created = try #require(model.tree.tags.values.first { $0.name == "golf" })
        #expect(created.parentInstanceID == nil)
        #expect(created.instanceID != FixtureCatalog.golf.instanceID)
        let row = try #require(model.documents.first { $0.instanceID == Self.electricityBill })
        #expect(row.tagIDs == [FixtureCatalog.tax.instanceID, created.instanceID])
        #expect(model.tagChoices.map(\.path) == ["Auto", "Auto › Golf", "golf", "Important", "Tax"])
    }

    // MARK: A title that is not saved

    /// A rename and a move to the trash from another device that the library has not read yet.
    private func renameAndTrash(_ instanceID: UUID, in container: ModelContainer, trash: Bool) throws {
        let other = ModelContext(container)
        let document = try #require(try other.fetch(FetchDescriptor<Document>()).first { $0.instanceID == instanceID })
        document.title = "Renamed on the iPhone"
        if trash { document.deletedAt = .now }
        try other.save()
    }

    /// The user typed a title while the other device moved the document to the trash: the edit is refused, and
    /// the draft shows the stored title again instead of text that is not stored (reviews of pklnx/dokumentum-legacy#57).
    @Test func aRefusedTitleShowsTheStoredTitleAgain() throws {
        let (model, container) = try makeModel()
        model.selectedDocumentID = Self.electricityBill
        var draft = TitleDraft()
        draft.show(Self.electricityBill, title: "Electricity bill October")
        draft.text = "Mine"
        try renameAndTrash(Self.electricityBill, in: container, trash: true)

        model.commitTitle(&draft)
        #expect(draft.text == "Renamed on the iPhone")
        #expect(draft.base == draft.text)
        #expect(draft.commit() == nil, "a refused draft is not saved again")
        #expect(model.snapshot.documents.first { $0.instanceID == Self.electricityBill }?.isTrashed == true)
        // Out of the Inbox list: the panel closes.
        #expect(model.selectedDocumentID == nil)
        #expect(!model.isInfoPresented)
        // No "could not be saved" line: the document left the list (maintainer decision on pklnx/dokumentum-legacy#74).
        #expect(model.titleSaveFailure == nil)
    }

    /// A save that fails is rolled back: the draft shows the stored title, which the library read again.
    @Test func aFailedTitleSaveShowsTheStoredTitleAgain() throws {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        let model = LibraryModel(source: FailingSaveSource(store: StoreLibrarySource(container: container)))
        model.selectedDocumentID = Self.electricityBill
        var draft = TitleDraft()
        draft.show(Self.electricityBill, title: "Electricity bill October")
        draft.text = "Mine"
        try renameAndTrash(Self.electricityBill, in: container, trash: false)

        model.commitTitle(&draft)
        #expect(draft.text == "Renamed on the iPhone")
        #expect(draft.base == draft.text)
        #expect(draft.commit() == nil, "a failed draft is not saved again")
        #expect(model.selectedDocument?.title == "Renamed on the iPhone")
        #expect(!container.mainContext.hasChanges)
        #expect(model.titleSaveFailure == Self.electricityBill, "the panel says the title was not saved")
    }

    /// The "could not be saved" line stays until the next edit, typing in the field, or another document opens
    /// (maintainer decision on pklnx/dokumentum-legacy#74).
    @Test func theNotSavedLineLastsUntilTheNextEditOrSelection() throws {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        let model = LibraryModel(source: FailingSaveSource(store: StoreLibrarySource(container: container)))
        model.selectedDocumentID = Self.electricityBill
        func failTitle() {
            var draft = TitleDraft()
            draft.show(Self.electricityBill, title: "Electricity bill October")
            draft.text = "Mine"
            model.commitTitle(&draft)
        }

        failTitle()
        #expect(model.titleSaveFailure == Self.electricityBill)
        model.titleEditStarted()
        #expect(model.titleSaveFailure == nil, "typing ends it")

        failTitle()
        model.edit(.inbox(false), of: Self.electricityBill)
        #expect(model.titleSaveFailure == nil, "the next edit ends it")

        failTitle()
        model.selectedDocumentID = Self.medicalInvoice
        #expect(model.titleSaveFailure == nil, "another document ends it")
    }

    /// `-UITestFailingSaves` (the UI test of the "could not be saved" line) applies only when asked for and only
    /// to an in-memory store, never to a store on disk.
    @Test func failingSavesAreOnlyForInMemoryStores() throws {
        let inMemory = try makeInMemoryContainer()
        #expect(UITestFailingSaves.isRequested(for: inMemory, arguments: ["-UITestFailingSaves", "YES"]))
        #expect(!UITestFailingSaves.isRequested(for: inMemory, arguments: ["-UITestSeed", "YES"]))

        let folder = FileManager.default.temporaryDirectory.appending(path: "FailingSaves-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let onDisk = try ArchiveStore.open(
            ArchiveStore.configuration(for: .local, at: folder.appending(path: "Test.store")))
        #expect(!UITestFailingSaves.isRequested(for: onDisk, arguments: ["-UITestFailingSaves", "YES"]))
    }

    /// A document deleted on the other device: the library reads it again, the document leaves the list and the
    /// panel closes.
    @Test func aTitleForADeletedDocumentClosesThePanel() throws {
        let (model, container) = try makeModel()
        model.selectedDocumentID = Self.electricityBill
        model.isInfoPresented = true
        var draft = TitleDraft()
        draft.show(Self.electricityBill, title: "Electricity bill October")
        draft.text = "Mine"
        let other = ModelContext(container)
        for document in try other.fetch(FetchDescriptor<Document>()) where document.instanceID == Self.electricityBill {
            other.delete(document)
        }
        try other.save()

        model.commitTitle(&draft)
        #expect(!model.snapshot.documents.contains { $0.instanceID == Self.electricityBill })
        #expect(model.selectedDocumentID == nil)
        #expect(!model.isInfoPresented)
        #expect(model.titleSaveFailure == nil)
    }

    /// Counter-check: a saved title and an unchanged one keep the draft as typed.
    @Test func aSavedTitleKeepsTheDraft() throws {
        let (model, _) = try makeModel()
        model.selectedDocumentID = Self.electricityBill
        var draft = TitleDraft()
        draft.show(Self.electricityBill, title: "Electricity bill October")
        draft.text = "Electricity bill November "
        model.commitTitle(&draft)
        #expect(draft.text == "Electricity bill November ")
        #expect(model.selectedDocument?.title == "Electricity bill November")
        draft.text = "Electricity bill November  "
        model.commitTitle(&draft)
        #expect(draft.text == "Electricity bill November  ", "unchanged after trimming")
        #expect(draft.commit() == nil)
        #expect(model.titleSaveFailure == nil)
    }

    /// The fixtures of unit tests take no edits; the info panel shows them read only.
    @Test func aSourceWithoutAnEditorTakesNoEdits() {
        let model = LibraryModel(source: FixtureLibrarySource())
        #expect(!model.canEdit)
        #expect(model.edit(.title("Neu"), of: Self.electricityBill) == nil)
        #expect(model.documents.first { $0.instanceID == Self.electricityBill }?.title == "Electricity bill October")
    }
}

private struct SaveFailed: Error {}

/// The store's library with an editor whose saves fail (a full disk, a store error).
private struct FailingSaveSource: LibrarySource {
    let store: StoreLibrarySource

    var changes: AsyncStream<Void> { store.changes }

    @MainActor func snapshot() -> LibrarySnapshot { store.snapshot() }

    func loadPDF(instanceID: UUID) async -> PDFLoadState { await store.loadPDF(instanceID: instanceID) }

    @MainActor var editor: DocumentEditor? {
        DocumentEditor(context: store.container.mainContext, save: { _ in throw SaveFailed() })
    }
}
