import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// Favorites in the library (pklnx/dokumentum-legacy#14, part 3; plan §4, maintainer decision Q5), on an in-memory store with the sample
/// documents (the electricity bill and the car insurance are favorites): the toolbar star and the info panel's switch
/// both go through `LibraryModel.setFavorite`, and the Favorites row's list and count follow at once; a trashed favorite
/// keeps its flag and leaves the row; the Favorites chip is suggested and saves into a view.
@MainActor
struct FavoritesLibraryTests {
    private static let electricityBill = FixtureCatalog.documentID(1)
    private static let medicalInvoice = FixtureCatalog.documentID(2)
    private static let carInsurance = FixtureCatalog.documentID(7)

    private func makeModel() throws -> (LibraryModel, ModelContainer) {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        return (LibraryModel(source: StoreLibrarySource(container: container)), container)
    }

    @Test func theFavoritesRowListsAndCountsTheSampleFavorites() throws {
        let (model, _) = try makeModel()
        #expect(model.counts.count(for: .favorites) == 2)
        // What ⌘5 and the sidebar row select.
        model.selection = .favorites
        #expect(model.documents.map(\.instanceID) == [Self.electricityBill, Self.carInsurance])
        #expect(AccessibilityID.sidebarRow(.favorites) == AccessibilityID.sidebarFavorites)
    }

    /// The star (on the open document) and the switch (on the info panel's document) add and remove a favorite; the
    /// count and the list follow without waiting for a change event, and a document removed from the list closes.
    @Test func theStarAndTheSwitchToggleAFavorite() throws {
        let (model, container) = try makeModel()
        model.selectedDocumentID = Self.medicalInvoice
        #expect(model.selectedDocument?.isFavorite == false)
        #expect(model.setFavorite(true, of: Self.medicalInvoice) == .saved)
        #expect(model.selectedDocument?.isFavorite == true)
        #expect(model.counts.count(for: .favorites) == 3)
        #expect(model.setFavorite(true, of: Self.medicalInvoice) == .unchanged)

        model.selection = .favorites
        #expect(model.documents.map(\.instanceID) == [Self.electricityBill, Self.medicalInvoice, Self.carInsurance])
        model.selectedDocumentID = Self.medicalInvoice
        #expect(model.setFavorite(false, of: Self.medicalInvoice) == .saved)
        #expect(model.documents.map(\.instanceID) == [Self.electricityBill, Self.carInsurance])
        #expect(model.selectedDocumentID == nil)
        #expect(model.counts.count(for: .favorites) == 2)
        let stored = try ModelContext(container).fetch(FetchDescriptor<Document>()).filter(\.isFavorite)
        #expect(Set(stored.map(\.instanceID)) == [Self.electricityBill, Self.carInsurance])
    }

    /// A favorite trashed (here or on the other device) leaves the Favorites row and keeps its flag; restored, it is
    /// back. A trashed document is not edited.
    @Test func aTrashedFavoriteKeepsItsFlag() throws {
        let (model, container) = try makeModel()
        let other = ModelContext(container)
        let car = try #require(
            try other.fetch(FetchDescriptor<Document>()).first { $0.instanceID == Self.carInsurance })
        car.deletedAt = .now
        try other.save()
        model.reload()
        #expect(model.counts.count(for: .favorites) == 1)
        model.selection = .trash
        #expect(model.documents.first { $0.instanceID == Self.carInsurance }?.isFavorite == true)
        #expect(model.setFavorite(false, of: Self.carInsurance) == .trashed)

        car.deletedAt = nil
        try other.save()
        model.reload()
        model.selection = .favorites
        #expect(model.documents.map(\.instanceID) == [Self.electricityBill, Self.carInsurance])
    }

    /// "fav" suggests the Favorites chip, by its localized name; the chip narrows the list; a search in Favorites saves
    /// a view with the Favorites chip, which lists what the search listed.
    @Test func theChipIsSuggestedAndSavesIntoAView() throws {
        let (model, _) = try makeModel()
        model.selection = .all
        model.search.text = String(String(localized: "Favorites").prefix(3))
        #expect(model.searchSuggestions.contains(.favorites))
        #expect(model.name(of: .favorites) == "")
        model.search.tokens = [.favorites]
        #expect(model.search.text == "", "the chip stands for the words typed for it")
        #expect(model.documents.map(\.instanceID) == [Self.electricityBill, Self.carInsurance])
        model.search = LibrarySearch()
        model.selection = .trash
        model.search.text = String(String(localized: "Favorites").prefix(3))
        #expect(!model.searchSuggestions.contains(.favorites), "the chip is offered in the Trash")

        model.search = LibrarySearch(tokens: [.tag(FixtureCatalog.tax.instanceID)])
        model.selection = .favorites
        let searched = model.documents.map(\.instanceID)
        #expect(searched == [Self.electricityBill])
        #expect(model.saveViewCriteria?.tokens == [.favorites, .tag(FixtureCatalog.tax.instanceID)])
        model.beginSavingView()
        #expect(model.saveViewName == String(localized: "Favorites"))
        #expect(model.saveView())
        let view = try #require(model.snapshot.savedViews.first { $0.name == String(localized: "Favorites") })
        model.search = LibrarySearch()
        model.selection = .savedView(view.instanceID)
        #expect(model.savedViewNotice == nil)
        #expect(model.documents.map(\.instanceID) == searched)
    }
}
