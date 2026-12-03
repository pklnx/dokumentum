import AppIntents
import Foundation
import Testing

@testable import Dokumentum

/// "Open Document" (pklnx/dokumentum-legacy#13, part 3; plan §4, §6): `perform()` hands the document to the app's router with the reason
/// `.shortcut`; the library window that was active last takes it (`DocumentRouterTests`, `LibraryModelOpenTests`).
@MainActor
struct OpenDocumentIntentTests {
    private static let golfInspection = FixtureCatalog.documentID(8)

    private static func entity(_ id: UUID) -> DocumentEntity {
        DocumentEntity(
            id: id, title: "Golf inspection", correspondent: nil, documentType: "Invoice", tags: ["Auto › Golf"],
            documentDate: Date(timeIntervalSinceReferenceDate: 800_000_000),
            addedDate: Date(timeIntervalSinceReferenceDate: 800_000_000), isInbox: false)
    }

    @Test func itPutsOneShortcutRequestIntoTheRouter() async throws {
        let container = try makeInMemoryContainer()
        let router = DocumentRouter()
        let window = UUID()
        router.register(window)
        let services = IntentTestSupport.services(container, router: router)

        _ = try await IntentTestSupport.run(services) {
            try await OpenDocumentIntent(target: Self.entity(Self.golfInspection)).perform()
        }

        let request = try #require(router.take(for: window))
        #expect(request.instanceID == Self.golfInspection)
        #expect(request.reason == .shortcut)
        #expect(router.take(for: window) == nil, "one request")
    }

    /// With no library window open (the Mac), the router opens one, which then takes the request.
    @Test func withNoWindowOpenTheRouterOpensOne() async throws {
        let container = try makeInMemoryContainer()
        let router = DocumentRouter()
        var opened = 0
        router.openWindow = { opened += 1 }
        let services = IntentTestSupport.services(container, router: router)

        _ = try await IntentTestSupport.run(services) {
            try await OpenDocumentIntent(target: Self.entity(Self.golfInspection)).perform()
        }

        #expect(opened == 1)
        let window = UUID()
        router.register(window)
        #expect(router.take(for: window)?.instanceID == Self.golfInspection)
    }

    /// The model opens a shortcut's document in All Documents (the router's other end, as for Spotlight).
    @Test func theWindowOpensItInAllDocuments() throws {
        let model = LibraryModel(source: FixtureLibrarySource())
        model.open(Self.golfInspection, for: .shortcut)
        #expect(model.selection == .all)
        #expect(model.selectedDocumentID == Self.golfInspection)
    }
}
