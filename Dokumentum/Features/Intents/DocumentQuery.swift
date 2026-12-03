import AppIntents
import DokumentumKit
import Foundation

/// How Shortcuts finds documents (pklnx/dokumentum-legacy#13, part 3; plan §6). Every answer leaves out the trash: a trashed or gone document
/// is "not found".
struct DocumentQuery: EntityStringQuery {
    /// The app process only (T6): there is no App Intents extension, and none may open the store.
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    /// How many documents `suggestedEntities()` offers.
    static let suggestionLimit = 10

    /// What a search found: the first `IntentDialogText.findLimit` in list order, and the count of all matches.
    struct Found: Sendable {
        var entities: [DocumentEntity]
        var total: Int
    }

    /// The documents with these `instanceID`s that exist and are not in the trash, in the order asked.
    func entities(for identifiers: [UUID]) async throws -> [DocumentEntity] {
        let library = try await IntentLibrary.read(IntentServices.require(await IntentServices.current))
        let live = Dictionary(library.live.map { ($0.instanceID, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { live[$0].map(library.entity) }
    }

    func entities(matching string: String) async throws -> [DocumentEntity] {
        try await Self.find(string, in: IntentServices.require(await IntentServices.current)).entities
    }

    /// The newest documents of the Inbox (by when they were added), at most `suggestionLimit`.
    func suggestedEntities() async throws -> [DocumentEntity] {
        let library = try await IntentLibrary.read(IntentServices.require(await IntentServices.current))
        let newest = library.live.filter(\.isInbox).sorted { lhs, rhs in
            lhs.createdAt != rhs.createdAt
                ? lhs.createdAt > rhs.createdAt : lhs.instanceID.uuidString < rhs.instanceID.uuidString
        }
        return newest.prefix(Self.suggestionLimit).map(library.entity)
    }

    /// The search of the library's field with the scope All Documents (no trash), in list order: the app's one index
    /// (`SearchIndexer.search`), then `LibrarySearch.apply`. It waits until the index is `.ready`, so a launch in the
    /// background for this intent answers with the texts too; a build always ends `.ready`, so this cannot hang, and a
    /// cancelled intent ends the wait. A text without a term finds nothing.
    static func find(_ text: String, in services: IntentServices) async throws -> Found {
        let search = LibrarySearch(text: text, scope: .all)
        guard search.hasText else { return Found(entities: [], total: 0) }
        try await waitUntilReady(services.searcher)
        let result = await services.searcher.search(text)
        let library = try await IntentLibrary.read(services)
        let matches = search.apply(result, to: library.documents, selection: .all, tree: library.tree)
        return Found(entities: matches.prefix(IntentDialogText.findLimit).map(library.entity), total: matches.count)
    }

    /// Returns once the index is `.ready`, or when its updates end (the indexer stopped); throws when the task is
    /// cancelled.
    static func waitUntilReady(_ searcher: any DocumentSearching) async throws {
        // Subscribed before the state is read, so a `.ready` published in between is not missed.
        let updates = searcher.updates()
        if await searcher.state == .ready { return }
        for await state in updates where state == .ready {
            return
        }
        try Task.checkCancellation()
    }
}
