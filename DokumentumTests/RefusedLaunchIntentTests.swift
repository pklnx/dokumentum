import AppIntents
import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import Dokumentum

/// A refused launch (pklnx/dokumentum-legacy#54, PR B) switches every App Intent off: each throws `IntentServicesError.storeRefused` before it
/// touches the container, the importer, the searcher or the router. The spies count what reaches them; the store holds a
/// document that no answer may show.
@MainActor
struct RefusedLaunchIntentTests {
    /// A searcher that counts its calls.
    private final class SearcherSpy: DocumentSearching {
        private let count = Mutex(0)
        var calls: Int { count.withLock { $0 } }

        func search(_ text: String) async -> SearchResult {
            count.withLock { $0 += 1 }
            return SearchResult(matches: [], state: .ready)
        }

        func updates() -> AsyncStream<SearchIndexState> {
            count.withLock { $0 += 1 }
            return AsyncStream { $0.finish() }
        }

        var state: SearchIndexState {
            get async {
                count.withLock { $0 += 1 }
                return .ready
            }
        }
    }

    private struct Setup {
        let services: IntentServices
        let importer: StubImporter
        let searcher: SearcherSpy
        let router: DocumentRouter
        let container: ModelContainer
        let window: UUID
    }

    private func refusedSetup() throws -> Setup {
        let container = try makeInMemoryContainer()
        try IntentTestSupport.insertDocument(in: container, title: "Rechnung", createdAt: IntentTestSupport.now)
        let importer = StubImporter()
        let searcher = SearcherSpy()
        let router = DocumentRouter()
        let window = UUID()
        router.register(window)
        let services = IntentServices(
            container: container, importer: importer, searcher: searcher, router: router,
            refusal: StoreRefused(.unreadable))
        return Setup(
            services: services, importer: importer, searcher: searcher, router: router, container: container,
            window: window)
    }

    /// The error `body` throws, run with the refused services; `nil` if it did not throw an `IntentServicesError`.
    private func error<R>(_ setup: Setup, _ body: () async throws -> R) async -> IntentServicesError? {
        do {
            _ = try await IntentTestSupport.run(setup.services) { try await body() }
            return nil
        } catch {
            return error as? IntentServicesError
        }
    }

    private func expectUntouched(_ setup: Setup, _ name: String) throws {
        #expect(setup.importer.fileNames.isEmpty, "\(name): the importer was called")
        #expect(setup.importer.imageImports.isEmpty, "\(name): the importer was called")
        #expect(setup.searcher.calls == 0, "\(name): the searcher was called")
        #expect(setup.router.take(for: setup.window) == nil, "\(name): the router got a request")
        #expect(try IntentTestSupport.documents(in: setup.container).count == 1, "\(name): a document appeared")
    }

    /// Every intent and every query method throws `.storeRefused` on a refused launch and reaches nothing.
    @Test func everyIntentFailsOnARefusedLaunch() async throws {
        let id = UUID()
        let entity = DocumentEntity(
            id: id, title: "Rechnung", correspondent: nil, documentType: nil, tags: [], documentDate: Date(),
            addedDate: Date(), isInbox: true)

        let add = try refusedSetup()
        let addError = await error(add) {
            try await AddFileIntent(file: IntentFile(data: SyntheticPDF.make(pages: [["Neu"]]), filename: "Neu.pdf"))
                .perform()
        }
        #expect(addError == .storeRefused, "AddFile")
        try expectUntouched(add, "AddFile")

        let find = try refusedSetup()
        let findError = await error(find) { try await FindDocumentsIntent(text: "Rechnung").perform() }
        #expect(findError == .storeRefused, "FindDocuments")
        try expectUntouched(find, "FindDocuments")

        let open = try refusedSetup()
        let openError = await error(open) { try await OpenDocumentIntent(target: entity).perform() }
        #expect(openError == .storeRefused, "OpenDocument")
        try expectUntouched(open, "OpenDocument")

        let byID = try refusedSetup()
        let byIDError = await error(byID) { try await DocumentQuery().entities(for: [id]) }
        #expect(byIDError == .storeRefused, "DocumentQuery.entities(for:)")
        try expectUntouched(byID, "DocumentQuery.entities(for:)")

        let matching = try refusedSetup()
        let matchingError = await error(matching) { try await DocumentQuery().entities(matching: "Rechnung") }
        #expect(matchingError == .storeRefused, "DocumentQuery.entities(matching:)")
        try expectUntouched(matching, "DocumentQuery.entities(matching:)")

        let suggested = try refusedSetup()
        let suggestedError = await error(suggested) { try await DocumentQuery().suggestedEntities() }
        #expect(suggestedError == .storeRefused, "DocumentQuery.suggestedEntities()")
        try expectUntouched(suggested, "DocumentQuery.suggestedEntities()")
    }

    /// The same services without a refusal run: the error comes from the refusal alone.
    @Test func theSameServicesWithoutARefusalRun() async throws {
        let setup = try refusedSetup()
        var services = setup.services
        services.refusal = nil
        let found = try await IntentTestSupport.run(services) { try await DocumentQuery().suggestedEntities() }
        #expect(found.map(\.title) == ["Rechnung"])
        #expect(try IntentServices.require(services).refusal == nil)
        #expect(throws: IntentServicesError.storeRefused) { try IntentServices.require(setup.services) }
    }
}
