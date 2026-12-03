import AppIntents
import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// How Shortcuts finds documents (pklnx/dokumentum-legacy#13, part 3; plan §6): by `instanceID` (gone and trashed ones are not found), the
/// newest Inbox documents as suggestions, and one entity for copies sharing an `instanceID`.
@MainActor
struct DocumentQueryTests {
    private static let today = DeadlineDay(year: 2026, month: 11, day: 14)!
    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private static func days(_ count: Int) -> Date { start.addingTimeInterval(Double(count) * 86_400) }

    /// The documents asked for, in the order asked; a gone one and a trashed one are left out.
    @Test func entitiesForIdentifiersSkipGoneAndTrashed() async throws {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext, today: Self.today)
        let electricity = FixtureCatalog.documentID(1)
        let golf = FixtureCatalog.documentID(8)
        let carInsurance = FixtureCatalog.documentID(7)
        try IntentTestSupport.trash(carInsurance, in: container)
        let services = IntentTestSupport.services(container)

        let found = try await IntentTestSupport.run(services) {
            try await DocumentQuery().entities(for: [golf, UUID(), carInsurance, electricity])
        }
        #expect(found.map(\.id) == [golf, electricity])
    }

    /// An entity carries the document's values: the display title, correspondent, type, tag paths, the dates and the
    /// Inbox flag; its display shows the title and correspondent · date.
    @Test func anEntityCarriesTheDocumentsValues() async throws {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext, today: Self.today)
        let services = IntentTestSupport.services(container)
        let ids = [1, 2, 5].map(FixtureCatalog.documentID)
        let found = try await IntentTestSupport.run(services) { try await DocumentQuery().entities(for: ids) }
        let samples = FixtureCatalog.samples(today: Self.today).map(\.document)
        try #require(found.count == 3)

        let bill = found[0]
        let sample = try #require(samples.first { $0.instanceID == ids[0] })
        #expect(bill.title == "Electricity bill October")
        #expect(bill.correspondent == "Stadtwerke Musterstadt")
        #expect(bill.documentType == "Invoice")
        #expect(bill.tags == ["Tax"])
        #expect(bill.documentDate == sample.documentDate)
        #expect(bill.addedDate == sample.createdAt)
        #expect(bill.isInbox)
        let date = sample.documentDate.formatted(date: .abbreviated, time: .omitted)
        #expect(bill.subtitle == "Stadtwerke Musterstadt · \(date)")
        #expect(String(localized: bill.displayRepresentation.title) == "Electricity bill October")

        #expect(found[1].tags == ["Important", "Tax"], "sorted")
        // The app's language: the test host may run in German.
        let untitled = String(localized: "Untitled document")
        #expect(found[2].title == untitled, "an empty title reads as in the rows")
        #expect(String(localized: found[2].displayRepresentation.title) == untitled)
    }

    /// The suggestions: the 10 newest Inbox documents by when they were added, without the trash or filed ones.
    @Test func suggestionsAreTheTenNewestInboxDocuments() async throws {
        let container = try makeInMemoryContainer()
        var inbox: [UUID] = []
        for number in 1...12 {
            inbox.append(
                try IntentTestSupport.insertDocument(
                    in: container, title: "Inbox \(number)", createdAt: Self.days(number)))
        }
        try IntentTestSupport.insertDocument(in: container, title: "Filed", createdAt: Self.days(20), isInbox: false)
        try IntentTestSupport.insertDocument(in: container, title: "Trashed", createdAt: Self.days(21), trashed: true)
        let services = IntentTestSupport.services(container)

        let suggested = try await IntentTestSupport.run(services) { try await DocumentQuery().suggestedEntities() }
        #expect(suggested.map(\.id) == Array(inbox.reversed().prefix(DocumentQuery.suggestionLimit)))
        #expect(DocumentQuery.suggestionLimit == 10)
    }

    /// Two records sharing an `instanceID` (pklnx/dokumentum-legacy#205, pklnx/dokumentum-legacy#213) give one entity, from the **pick** (pklnx/dokumentum-legacy#344: the copy modified last);
    /// when the pick is in the trash, the document counts as trashed. The older copy has the earlier `createdAt` here, so
    /// the rule of before (the oldest copy) would show the other.
    @Test func copiesGiveOneEntityFromThePick() async throws {
        let container = try makeInMemoryContainer()
        let shared = UUID()
        try IntentTestSupport.insertDocument(
            in: container, title: "Original", instanceID: shared, createdAt: Self.days(1), modifiedAt: Self.days(1))
        try IntentTestSupport.insertDocument(
            in: container, title: "Kopie", instanceID: shared, createdAt: Self.days(2), modifiedAt: Self.days(5))
        let indexer = SearchIndexer(container: container)
        indexer.start()
        defer { indexer.stop() }
        let services = IntentTestSupport.services(container, searcher: indexer)

        let byID = try await IntentTestSupport.run(services) { try await DocumentQuery().entities(for: [shared]) }
        #expect(byID.map(\.title) == ["Kopie"])
        let searched = try await DocumentQuery.find("Kopie", in: services)
        #expect(searched.entities.map(\.id) == [shared], "one entity, not one per copy")
        #expect(searched.entities.map(\.title) == ["Kopie"])
        #expect(searched.total == 1)

        let context = container.mainContext
        for document in try context.fetch(FetchDescriptor<Document>()) where document.title == "Kopie" {
            document.deletedAt = Self.days(6)
        }
        try context.save()
        let afterTrash = try await IntentTestSupport.run(services) { try await DocumentQuery().entities(for: [shared]) }
        #expect(afterTrash.isEmpty, "the pick is in the trash")
    }

    /// Without services the query throws "Dokumentum is not ready." (the test host has them, so the seam is checked
    /// directly: `IntentServices.require`).
    @Test func theQueryReadsTheTestsServices() async throws {
        let container = try makeInMemoryContainer()
        let id = try IntentTestSupport.insertDocument(in: container, title: "Nur hier", createdAt: Self.start)
        let services = IntentTestSupport.services(container)
        let inside = try await IntentTestSupport.run(services) { try await DocumentQuery().entities(for: [id]) }
        #expect(inside.map(\.id) == [id])
        let outside = try await DocumentQuery().entities(for: [id])
        #expect(outside.isEmpty, "outside the override the launch's store is read, which has no such document")
    }
}
