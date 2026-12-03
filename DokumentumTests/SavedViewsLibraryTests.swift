import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// Saved views in the library (pklnx/dokumentum-legacy#15, part 4), on an in-memory store with the sample documents and their sample view
/// ("Stadtwerke Tax": the electricity bill and the water bill): "Save View…" saves the search and the view lists what the
/// search listed; a view with text waits for the index and shows its newest answer; rename, move and delete; a view whose
/// tag is gone or that a newer build set lists nothing and says why; a selected view deleted elsewhere falls back to All
/// Documents (Revision 1, N6). Each query is awaited through the model's tasks; nothing waits for time.
@MainActor
struct SavedViewsLibraryTests {
    private typealias SearchStub = LibraryModelSearchTests.SearchStub
    private static let sampleView = FixtureCatalog.savedViewID

    private static func id(_ number: Int) -> UUID { FixtureCatalog.documentID(number) }

    private static func ids(_ documents: [LibraryDocument]) -> [UUID] { documents.map(\.instanceID) }

    private func makeModel(_ stub: SearchStub = SearchStub()) throws -> (LibraryModel, ModelContainer) {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        return (LibraryModel(source: StoreLibrarySource(container: container), searcher: stub), container)
    }

    /// Selects `selection` and waits for the view's query, if it asked one.
    private static func select(_ selection: LibrarySelection, in model: LibraryModel) async {
        model.selection = selection
        await model.savedViewTask?.value
    }

    /// A view written by another device, with `filter` as it stored it.
    @discardableResult
    private static func insertView(_ name: String, filter: String, sortOrder: Int, into container: ModelContainer)
        throws -> UUID
    {
        let context = ModelContext(container)
        let view = SavedView(name: name, filter: filter, sortOrder: sortOrder)
        context.insert(view)
        try context.save()
        return view.instanceID
    }

    private static func storedFilter(of instanceID: UUID, in container: ModelContainer) throws -> String? {
        try ModelContext(container).fetch(FetchDescriptor<SavedView>()).first { $0.instanceID == instanceID }?.filter
    }

    // MARK: Saving and opening

    /// The sample view lists its two documents in list order, with no count and no query.
    @Test func theSampleViewListsItsDocuments() async throws {
        let (model, _) = try makeModel()
        #expect(model.snapshot.savedViews.map(\.name) == [FixtureCatalog.savedViewName])
        await Self.select(.savedView(Self.sampleView), in: model)
        #expect(Self.ids(model.documents) == [Self.id(1), Self.id(3)])
        #expect(model.savedViewNotice == nil)
        #expect(model.counts.count(for: .savedView(Self.sampleView)) == 0)
    }

    /// "Add Sample Documents" writes the sample view once, its chips naming the store's own records (fresh
    /// `instanceID`s), so it lists the same two documents; a second run adds no view.
    @Test func addSampleDocumentsWritesTheViewOnce() async throws {
        let container = try makeInMemoryContainer()
        try FixtureSeeder.addSampleDocuments(to: container.mainContext)
        try FixtureSeeder.addSampleDocuments(to: container.mainContext)
        let stored = try ModelContext(container).fetch(FetchDescriptor<SavedView>())
        #expect(stored.count == 1)
        #expect(stored.first?.id == Self.sampleView)
        #expect(stored.first?.instanceID != Self.sampleView)
        let model = LibraryModel(source: StoreLibrarySource(container: container))
        let view = try #require(model.snapshot.savedViews.first)
        await Self.select(.savedView(view.instanceID), in: model)
        let documents = try ModelContext(container).fetch(FetchDescriptor<Document>())
        let byInstance = Dictionary(uniqueKeysWithValues: documents.map { ($0.instanceID, $0.id) })
        #expect(model.documents.map { byInstance[$0.instanceID] } == [Self.id(1), Self.id(3)])
    }

    /// Save View… with a text and a chip in the Inbox: the Inbox becomes a chip, the name is prefilled with the text,
    /// the view goes after the sample one, and selecting it lists the same documents as the search did.
    @Test func aSavedSearchListsWhatTheSearchListed() async throws {
        let stub = SearchStub(["bill": [Self.id(1), Self.id(2), Self.id(3), Self.id(9)]])
        let (model, container) = try makeModel(stub)
        model.search.tokens = [.tag(FixtureCatalog.tax.instanceID)]
        model.search.text = "bill"
        await model.searchTask?.value
        let searched = Self.ids(model.documents)
        #expect(searched == [Self.id(1), Self.id(2)])
        #expect(model.canSaveView)

        model.beginSavingView()
        #expect(model.isSavingView)
        #expect(model.saveViewName == "bill")
        model.saveViewName = "Inbox bills"
        #expect(model.saveView())
        #expect(!model.isSavingView)
        let saved = try #require(model.snapshot.savedViews.last)
        #expect(model.snapshot.savedViews.map(\.name) == [FixtureCatalog.savedViewName, "Inbox bills"])
        #expect(
            try Self.storedFilter(of: saved.instanceID, in: container)
                == SavedViewCriteria(text: "bill", tokens: [.inbox, .tag(FixtureCatalog.tax.instanceID)])?.storedValue)

        // The search ends; the view alone lists the same rows.
        model.search = LibrarySearch()
        await Self.select(.savedView(saved.instanceID), in: model)
        #expect(Self.ids(model.documents) == searched)

        // A chip-only search in All Documents is prefilled with the first chip's name (inside the view, its text).
        model.selection = .all
        model.search.tokens = [.correspondent(FixtureCatalog.musterbank.instanceID)]
        model.beginSavingView()
        #expect(model.saveViewName == "Musterbank AG")
    }

    /// Inside a view, a new view combines: the view's chips and text with the search's.
    @Test func aSearchInsideAViewSavesTheCombinedCriteria() async throws {
        let (model, container) = try makeModel()
        await Self.select(.savedView(Self.sampleView), in: model)
        model.search.tokens = [.inbox]
        #expect(Self.ids(model.documents) == [Self.id(1)])
        model.beginSavingView()
        #expect(model.saveView())
        let saved = try #require(model.snapshot.savedViews.last)
        let expected = SavedViewCriteria(
            text: "",
            tokens: [
                .correspondent(FixtureCatalog.stadtwerke.instanceID), .tag(FixtureCatalog.tax.instanceID), .inbox,
            ])
        #expect(try Self.storedFilter(of: saved.instanceID, in: container) == expected?.storedValue)
    }

    /// "Save View…" is disabled with the scope "this list" in the Trash and Deadlines, and for a source that writes no
    /// views; the scope All Documents enables it there.
    @Test func saveViewIsDisabledWhereNoViewCanHoldTheSearch() throws {
        let (model, _) = try makeModel()
        #expect(!model.canSaveView, "no search")
        model.search.tokens = [.tag(FixtureCatalog.tax.instanceID)]
        for selection in [LibrarySelection.trash, .upcoming] {
            model.selection = selection
            #expect(!model.canSaveView, "\(selection)")
            model.search.scope = .all
            #expect(model.canSaveView, "\(selection), All Documents")
            model.search.scope = .selection
        }
        let fixtures = LibraryModel(source: FixtureLibrarySource())
        fixtures.search.tokens = [.inbox]
        #expect(!fixtures.canSaveView)
    }

    // MARK: Text and the index

    /// A view with text asks the index: it lists nothing until the answer, shows the indexing line while the index
    /// builds, and an index update's newer answer replaces the older one; another view's late answer is dropped.
    @Test func aViewWithTextWaitsForItsResultAndTheNewestWins() async throws {
        let stub = SearchStub(["bill": [Self.id(1), Self.id(2), Self.id(3)], "water": [Self.id(3)]])
        let (model, container) = try makeModel(stub)
        let bills = try Self.insertView(
            "Bills", filter: SavedViewCriteria(text: "bill", tokens: [])!.storedValue, sortOrder: 5_000,
            into: container)
        let water = try Self.insertView(
            "Water", filter: SavedViewCriteria(text: "water", tokens: [])!.storedValue, sortOrder: 6_000,
            into: container)
        model.reload()
        let observing = Task { await model.observeSearchIndex() }
        defer { observing.cancel() }
        await stub.subscribed.wait(for: 1)

        let held = stub.gate("bill")
        defer { held.release() }
        model.selection = .savedView(bills)
        let billsQuery = model.savedViewTask
        await held.reached()
        #expect(model.documents.isEmpty, "listed before the index answered")
        held.release()
        await billsQuery?.value
        #expect(Self.ids(model.documents) == [Self.id(1), Self.id(2), Self.id(3)])

        // The index changes (a text was indexed): the view asks again, and the newer answer replaces the older one.
        stub.answer("bill", with: [Self.id(1)])
        stub.publish(.building(indexed: 1, total: 4))
        try await TestSupport.waitUntil { Self.ids(model.documents) == [Self.id(1)] }
        #expect(model.indexingProgress?.indexed == 1, "no indexing line for a view with text")

        // A late answer for a view no longer selected is dropped.
        let late = stub.gate("bill")
        defer { late.release() }
        stub.publish(.building(indexed: 2, total: 4))
        await late.reached()
        let lateQuery = model.savedViewTask
        await Self.select(.savedView(water), in: model)
        #expect(Self.ids(model.documents) == [Self.id(3)])
        late.release()
        await lateQuery?.value
        #expect(Self.ids(model.documents) == [Self.id(3)])
        #expect(model.savedViewResult?.instanceID == water)
    }

    // MARK: Rename, move, delete

    /// Rename writes the name alone; Move Up and Move Down change the order by one; delete removes the view, and a
    /// selected one falls back to All Documents.
    @Test func renameMoveAndDelete() async throws {
        let (model, container) = try makeModel()
        model.search.tokens = [.inbox]
        model.selection = .all
        model.beginSavingView()
        model.saveViewName = "Second"
        #expect(model.saveView())
        model.beginSavingView()
        model.saveViewName = "Third"
        #expect(model.saveView())
        model.search = LibrarySearch()
        #expect(model.snapshot.savedViews.map(\.name) == [FixtureCatalog.savedViewName, "Second", "Third"])

        let sample = try #require(model.snapshot.savedView(Self.sampleView))
        let filter = try Self.storedFilter(of: Self.sampleView, in: container)
        model.beginRenaming(sample)
        #expect(model.renamingView == sample)
        #expect(model.renameViewName == FixtureCatalog.savedViewName)
        #expect(model.rename(sample, to: "  Strom und Steuer ") == .saved)
        #expect(model.renamingView == nil)
        #expect(model.snapshot.savedView(Self.sampleView)?.name == "Strom und Steuer")
        #expect(try Self.storedFilter(of: Self.sampleView, in: container) == filter)

        let third = try #require(model.snapshot.savedViews.last)
        #expect(!model.canMoveDown(third))
        #expect(model.canMoveUp(third))
        #expect(model.move(third, by: -1) == .saved)
        #expect(model.snapshot.savedViews.map(\.name) == ["Strom und Steuer", "Third", "Second"])
        let first = try #require(model.snapshot.savedViews.first)
        #expect(!model.canMoveUp(first))
        #expect(model.move(first, by: 1) == .saved)
        #expect(model.snapshot.savedViews.map(\.name) == ["Third", "Strom und Steuer", "Second"])
        // The Mac's drag: the last view to the top.
        #expect(model.moveSavedViews(fromOffsets: [2], toOffset: 0) == .saved)
        #expect(model.snapshot.savedViews.map(\.name) == ["Second", "Third", "Strom und Steuer"])

        await Self.select(.savedView(Self.sampleView), in: model)
        let renamed = try #require(model.snapshot.savedView(Self.sampleView))
        model.beginDeleting(renamed)
        #expect(model.deletingView == renamed)
        #expect(model.delete(renamed) == .saved)
        #expect(model.deletingView == nil)
        #expect(model.snapshot.savedViews.map(\.name) == ["Second", "Third"])
        #expect(model.selection == .all)
        // Its documents stay.
        #expect(model.documents.contains { $0.instanceID == Self.id(1) })
    }

    /// The selected view is deleted on the other device: after the next read the selection is All Documents, with the
    /// search kept, and no alert (Revision 1, N6).
    @Test func aSelectedViewDeletedElsewhereFallsBackToAllDocuments() async throws {
        let (model, container) = try makeModel()
        await Self.select(.savedView(Self.sampleView), in: model)
        model.search.tokens = [.inbox]
        let elsewhere = ModelContext(container)
        for view in try elsewhere.fetch(FetchDescriptor<SavedView>()) { elsewhere.delete(view) }
        try elsewhere.save()

        model.reload()
        #expect(model.selection == .all)
        #expect(model.search.tokens == [.inbox])
        #expect(model.snapshot.savedViews.isEmpty)
        let inbox = LibrarySelection.inbox.filter(model.snapshot.documents, in: model.tree)
        #expect(Self.ids(model.documents) == Self.ids(inbox))
        #expect(!model.savedViewEditFailed)
    }

    // MARK: Views that list nothing

    /// A view whose tag is gone lists nothing and says so; the next read with the tag back would show it again.
    @Test func aDeletedTagGivesTheNotice() async throws {
        let (model, container) = try makeModel()
        let context = ModelContext(container)
        let taxID = FixtureCatalog.tax.instanceID
        for tag in try context.fetch(FetchDescriptor<DokumentumCore.Tag>()) where tag.instanceID == taxID {
            context.delete(tag)
        }
        try context.save()
        model.reload()
        await Self.select(.savedView(Self.sampleView), in: model)
        #expect(model.selectedSavedView?.content == .missingReference)
        #expect(model.savedViewNotice == .missingReference)
        #expect(model.documents.isEmpty)
        // A search inside it finds nothing; the scope All Documents is not the view's list, so no notice there.
        model.search.text = "x"
        #expect(model.savedViewNotice == .missingReference)
        model.search.scope = .all
        #expect(model.savedViewNotice == nil)
    }

    /// A view a newer build set, and one that cannot be read, list nothing, say why, and can still be renamed, with the
    /// stored filter kept byte for byte.
    @Test func aNewerOrUnreadableViewSaysWhy() async throws {
        let (model, container) = try makeModel()
        let newerFilter = #"{"v":1,"text":"","tokens":[{"kind":"inbox","negated":true}]}"#
        let newer = try Self.insertView("Newer", filter: newerFilter, sortOrder: 5_000, into: container)
        let unreadable = try Self.insertView("Broken", filter: "[]", sortOrder: 6_000, into: container)
        model.reload()

        await Self.select(.savedView(newer), in: model)
        #expect(model.savedViewNotice == .newer)
        #expect(model.documents.isEmpty)
        #expect(!model.canSaveView)
        let view = try #require(model.selectedSavedView)
        #expect(model.rename(view, to: "Newer, renamed") == .saved)
        #expect(try Self.storedFilter(of: newer, in: container) == newerFilter)
        #expect(model.selection == .savedView(newer), "a newer view stays selected")

        await Self.select(.savedView(unreadable), in: model)
        #expect(model.savedViewNotice == .unreadable)
        #expect(model.documents.isEmpty)
    }

    // MARK: Failed saves

    /// The store's library with views that cannot be saved.
    private struct FailingViewsSource: LibrarySource {
        struct SaveFailed: Error {}
        let store: StoreLibrarySource

        var changes: AsyncStream<Void> { store.changes }
        @MainActor func snapshot() -> LibrarySnapshot { store.snapshot() }
        func loadPDF(instanceID: UUID) async -> PDFLoadState { await store.loadPDF(instanceID: instanceID) }
        @MainActor var savedViewEditor: SavedViewEditor? {
            SavedViewEditor(context: store.container.mainContext, save: { _ in throw SaveFailed() })
        }
    }

    /// A failed save says so, and the store keeps what it had.
    @Test func aFailedSaveSaysSo() throws {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        let model = LibraryModel(source: FailingViewsSource(store: StoreLibrarySource(container: container)))
        model.search.tokens = [.inbox]
        model.beginSavingView()
        #expect(!model.saveView())
        #expect(model.savedViewSaveFailed)
        #expect(model.snapshot.savedViews.count == 1)

        let sample = try #require(model.snapshot.savedView(Self.sampleView))
        #expect(model.rename(sample, to: "Lost") == nil)
        #expect(model.savedViewEditFailed)
        #expect(model.snapshot.savedView(Self.sampleView)?.name == FixtureCatalog.savedViewName)
        #expect(!container.mainContext.hasChanges)
    }
}
