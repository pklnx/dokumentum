import AppIntents
import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import Dokumentum

/// "Find Documents" (pklnx/dokumentum-legacy#13, part 3; plan §6; maintainer decision Q3): the library's search in All Documents (no trash), in
/// list order, at most 50 documents and the count of all matches; it waits until the index is ready. `perform()` and
/// `DocumentQuery.find` against an in-memory container with the sample documents and the app's `SearchIndexer`.
@MainActor
struct FindDocumentsIntentTests {
    private static let today = DeadlineDay(year: 2026, month: 11, day: 14)!
    private static let golfInspection = FixtureCatalog.documentID(8)

    /// The sample documents, indexed by a running `SearchIndexer`.
    private static func samples() throws -> (ModelContainer, SearchIndexer) {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext, today: today)
        let indexer = SearchIndexer(container: container)
        indexer.start()
        return (container, indexer)
    }

    private static func perform(_ text: String, _ services: IntentServices) async throws -> [DocumentEntity] {
        try await IntentTestSupport.run(services) { try await FindDocumentsIntent(text: text).perform() }.value ?? []
    }

    /// A word only in a document's text ("Autohaus" is in the golf inspection's letter, nowhere in its metadata).
    @Test func aWordInATextFindsThatDocument() async throws {
        let (container, indexer) = try Self.samples()
        defer { indexer.stop() }
        let found = try await Self.perform("Autohaus", IntentTestSupport.services(container, searcher: indexer))
        #expect(found.map(\.id) == [Self.golfInspection])
        #expect(found.first?.title == "Golf inspection")
        #expect(found.first?.tags == ["Auto › Golf"])
    }

    /// A correspondent's name finds its documents, in list order (the newest document date first).
    @Test func aCorrespondentsNameFindsItsDocumentsInListOrder() async throws {
        let (container, indexer) = try Self.samples()
        defer { indexer.stop() }
        let found = try await Self.perform("Musterbank", IntentTestSupport.services(container, searcher: indexer))
        #expect(found.map(\.id) == [4, 5, 6, 7].map(FixtureCatalog.documentID))
        #expect(found.allSatisfy { $0.correspondent == "Musterbank AG" })
        #expect(
            found.first(where: { $0.id == FixtureCatalog.documentID(5) })?.title
                == String(localized: "Untitled document"))
    }

    /// The archive serial number (pklnx/dokumentum-legacy#14, part 3): "ASN 2" finds the car insurance through the same search, and only it;
    /// "0002" finds it by the number too.
    @Test func anArchiveSerialNumberFindsItsDocument() async throws {
        let (container, indexer) = try Self.samples()
        defer { indexer.stop() }
        let services = IntentTestSupport.services(container, searcher: indexer)
        let carInsurance = FixtureCatalog.documentID(7)
        #expect(try await Self.perform("ASN 2", services).map(\.id) == [carInsurance])
        #expect(try await Self.perform("asn0002", services).map(\.id) == [carInsurance])
        #expect(try await Self.perform("0002", services).map(\.id) == [carInsurance])
        #expect(try await Self.perform("ASN 5", services).isEmpty)
    }

    /// A trashed document is never found, also by a word in its text.
    @Test func aTrashedDocumentIsNeverFound() async throws {
        let (container, indexer) = try Self.samples()
        defer { indexer.stop() }
        try IntentTestSupport.trash(Self.golfInspection, in: container)
        let services = IntentTestSupport.services(container, searcher: indexer)
        #expect(try await Self.perform("Autohaus", services).isEmpty)
        #expect(try await Self.perform("Golf", services).isEmpty)
        let found = try await IntentTestSupport.run(services) { try await DocumentQuery.find("Autohaus", in: services) }
        #expect(found.total == 0)
    }

    /// 60 matches: the first 50 in list order are returned, and the count is of all 60 (the dialog's input, N6).
    @Test func sixtyMatchesReturnTheFirstFiftyAndCountSixty() async throws {
        let container = try makeInMemoryContainer()
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        for number in 1...60 {
            try IntentTestSupport.insertDocument(
                in: container, title: "Beleg \(number)", createdAt: start.addingTimeInterval(Double(number) * 86_400))
        }
        let indexer = SearchIndexer(container: container)
        indexer.start()
        defer { indexer.stop() }
        let services = IntentTestSupport.services(container, searcher: indexer)

        let found = try await DocumentQuery.find("Beleg", in: services)
        #expect(found.total == 60)
        #expect(found.entities.count == 50)
        #expect(
            found.entities.map(\.title) == (11...60).reversed().map { "Beleg \($0)" }, "the newest 50, newest first")

        let performed = try await Self.perform("Beleg", services)
        #expect(performed.map(\.id) == found.entities.map(\.id))
    }

    /// A text without a term (spaces, punctuation) finds nothing, rather than every document.
    @Test func aTextWithoutATermFindsNothing() async throws {
        let (container, indexer) = try Self.samples()
        defer { indexer.stop() }
        let services = IntentTestSupport.services(container, searcher: indexer)
        #expect(try await Self.perform(" … ", services).isEmpty)
        #expect(try await DocumentQuery.find("", in: services).total == 0)
    }

    /// The search waits until the index is ready (a launch in the background for this intent): while the build is held
    /// after its first text batch, the intent searches nothing; once it is released, the search runs on the ready index
    /// and finds the word in the text.
    @Test func itWaitsUntilTheIndexIsReady() async throws {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext, today: Self.today)
        let held = Checkpoint()
        defer { held.release() }
        let indexer = SearchIndexer(
            container: container, textBatchBytes: 1, hooks: SearchIndexer.Hooks(afterBatch: { _ in await held.pass() }))
        let spy = SearcherSpy(base: indexer)
        indexer.start()
        defer { indexer.stop() }
        await held.reached()
        #expect(await indexer.state != .ready)

        let services = IntentTestSupport.services(container, searcher: spy)
        let find = Task { try await Self.perform("Autohaus", services) }
        // The intent either subscribes to the index's updates (it waits) or searches at once (it does not).
        #expect(await spy.touched.wait(for: 1))
        held.release()
        let found = try await find.value

        #expect(spy.searchedStates == [.ready], "searched once, on the ready index")
        #expect(found.map(\.id) == [Self.golfInspection])
    }

    /// A cancelled intent ends its wait for the index (the system cancels it), so it never hangs.
    @Test func aCancelledWaitEnds() async throws {
        let container = try makeInMemoryContainer()
        let held = Checkpoint()
        defer { held.release() }
        FixtureSeeder.seedForUITests(container.mainContext, today: Self.today)
        let indexer = SearchIndexer(
            container: container, textBatchBytes: 1, hooks: SearchIndexer.Hooks(afterBatch: { _ in await held.pass() }))
        let spy = SearcherSpy(base: indexer)
        indexer.start()
        defer { indexer.stop() }
        await held.reached()

        let wait = Task { try await DocumentQuery.waitUntilReady(spy) }
        #expect(await spy.touched.wait(for: 1))
        wait.cancel()
        await #expect(throws: CancellationError.self) { try await wait.value }
        #expect(spy.searchedStates.isEmpty)
    }
}

/// The app's search index, recording what the intent asks: every subscription and search fires `touched`, and each
/// search notes the index's state at that moment.
final class SearcherSpy: DocumentSearching {
    let base: any DocumentSearching
    let touched = TestSignal()
    private let states = Mutex<[SearchIndexState]>([])

    init(base: any DocumentSearching) {
        self.base = base
    }

    var searchedStates: [SearchIndexState] { states.withLock { $0 } }

    func search(_ text: String) async -> SearchResult {
        let state = await base.state
        states.withLock { $0.append(state) }
        touched.fire()
        return await base.search(text)
    }

    func updates() -> AsyncStream<SearchIndexState> {
        let updates = base.updates()
        touched.fire()
        return updates
    }

    var state: SearchIndexState {
        get async { await base.state }
    }
}
