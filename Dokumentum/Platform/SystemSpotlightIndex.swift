import CoreSpotlight
import DokumentumCore
import DokumentumKit
import Foundation
import Synchronization
import UniformTypeIdentifiers

/// The system's Spotlight index behind `SpotlightIndexing` (pklnx/dokumentum-legacy#13, part 2; plan §2, §5): a thin wrapper of one named
/// `CSSearchableIndex`, and **the app's only `CoreSpotlight` code** (`check-project.py` pins the import to this file and
/// its mapping test). Only a launch whose `SpotlightIndexChoice` is `.system` creates it: never a test run, never a
/// `-UITest*` launch, never an in-memory store; `init` refuses a test run and a `-UITest*` launch. So no test reaches
/// the system's index; it is compiled, and exercised only on the maintainer's signed builds (M1).
///
/// - **One named index** (`documents`) for everything, the delegate's requests included (N8): the default index does
///   not support batching (the header). On iOS with the protection class `.complete` (Q6): the items are unreadable
///   while the iPhone is locked, and a batch that fails then is pushed again at the next scene activation or save.
/// - **The batch mapping:** `beginBatch` is `beginIndexBatch`, `endBatch(expected:new:)` is
///   `endIndexBatch(expectedClientState:newClientState:)` (`CSIndexErrorCodeMismatchedClientState` becomes
///   `SpotlightIndexError.mismatchedClientState`). The header has no call that drops an open batch, so
///   **`abandonBatch()` ends it with an expected client state that cannot match** (a fresh random value): the end fails
///   with a mismatch and the next `beginIndexBatch` meets no open batch. Whether the system drops the items `index`
///   already journaled is not in the header and cannot be checked by hand (pklnx/dokumentum-legacy#231 review A, N1): the engine assumes it
///   may not, notes every batch's identifiers as in flight before it begins, and the next pass asks for them again.
/// - **The delegate** (`SpotlightReindexDelegate`) is held here: `indexDelegate` is weak.
final class SystemSpotlightIndex: SpotlightIndexing, @unchecked Sendable {
    /// The index's name: the handle of its client state (the header).
    static let indexName = "documents"

    /// How many were created in this process: `AppHostTests` asserts none in the test host.
    static var instancesCreated: Int { created.withLock { $0 } }
    private static let created = Mutex(0)

    // The engine (`SpotlightIndexer`, an actor) makes one call at a time and awaits each, as the header asks of a
    // batching client; the delegate never calls the index itself. The delegate is set once, at launch.
    private let index: CSSearchableIndex
    private let delegate = Mutex<SpotlightReindexDelegate?>(nil)

    init() {
        precondition(!TestEnvironment.isRunningTests, "The system Spotlight index is never used in a test run.")
        precondition(
            !SpotlightIndexChoice.isUITestLaunch(arguments: ProcessInfo.processInfo.arguments),
            "The system Spotlight index is never used in a -UITest* launch.")
        Self.created.withLock { $0 += 1 }
        #if os(iOS)
            index = CSSearchableIndex(name: Self.indexName, protectionClass: .complete)
        #else
            index = CSSearchableIndex(name: Self.indexName)
        #endif
    }

    /// Sets and keeps the delegate that hands the system's re-index requests to the indexer (N8). Before the app
    /// finishes launching.
    func setDelegate(_ delegate: SpotlightReindexDelegate) {
        self.delegate.withLock { $0 = delegate }
        index.indexDelegate = delegate
    }

    func isAvailable() async -> Bool {
        CSSearchableIndex.isIndexingAvailable()
    }

    func lastClientState() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            index.fetchLastClientState { state, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: state)
                }
            }
        }
    }

    func beginBatch() async throws {
        index.beginBatch()
    }

    func index(_ items: [SpotlightItem]) async throws {
        try await index.indexSearchableItems(items.map(Self.searchableItem))
    }

    func delete(identifiers: [String]) async throws {
        try await index.deleteSearchableItems(withIdentifiers: identifiers)
    }

    func deleteAll() async throws {
        try await index.deleteAllSearchableItems()
    }

    func endBatch(expected: Data?, new: Data) async throws {
        do {
            try await index.endIndexBatch(expectedClientState: expected, newClientState: new)
        } catch let error as CSIndexError where error.code == .mismatchedClientState {
            throw SpotlightIndexError.mismatchedClientState
        }
    }

    func abandonBatch() async {
        // An expected state that cannot be the stored one: the end fails with a mismatch, and the batch is ended.
        let unmatchable = Self.unmatchableClientState()
        do {
            try await index.endIndexBatch(expectedClientState: unmatchable, newClientState: unmatchable)
            Log.spotlight.error("An abandoned Spotlight batch was committed")
        } catch {
            // Expected: the mismatch. The batch is ended either way.
        }
    }

    // MARK: The mapping (object level; `SystemSpotlightIndexMappingTests`)

    /// A client state no batch ever writes (`SpotlightState.nextClientState` is `<generation>/<count>`).
    static func unmatchableClientState() -> Data {
        Data("abandoned/\(UUID().uuidString)".utf8)
    }

    /// The item Spotlight gets for `item` (plan §1): every attribute of the value, `expirationDate` (the value's
    /// `distantFuture`; the system's default is one month), the domain, and the description as given: never text of the
    /// document, which goes into `textContent` only (searchable, never shown, Q1).
    static func searchableItem(_ item: SpotlightItem) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: UTType(item.contentType) ?? .pdf)
        attributes.title = item.title
        attributes.contentDescription = item.contentDescription.isEmpty ? nil : item.contentDescription
        attributes.keywords = item.keywords
        attributes.textContent = item.textContent.isEmpty ? nil : item.textContent
        attributes.contentCreationDate = item.contentCreationDate
        attributes.addedDate = item.addedDate
        attributes.contentModificationDate = item.contentModificationDate
        attributes.thumbnailData = item.thumbnailData
        let searchable = CSSearchableItem(
            uniqueIdentifier: item.identifier, domainIdentifier: item.domainIdentifier, attributeSet: attributes)
        searchable.expirationDate = item.expirationDate ?? .distantFuture
        return searchable
    }
}

/// Hands the system's re-index requests to the indexer (plan §3, N8): "reindex all" as a full pass, "reindex these" as a
/// refresh of those identifiers. Both go through the app's own named index, whatever index the system passes, and the
/// acknowledgement is called **only after** the pass that serves the request has ended, its state written (the header:
/// "once any client state information has been persisted"). `SystemSpotlightIndex` keeps it alive.
final class SpotlightReindexDelegate: NSObject, CSSearchableIndexDelegate, Sendable {
    private let reindexAll: @Sendable () async -> Void
    private let reindex: @Sendable (Set<UUID>) async -> Void

    /// - Parameters:
    ///   - reindexAll: returns once the full pass has ended (`SpotlightIndexer.reindexAllAndWait`).
    ///   - reindex: returns once those items are pushed or deleted (`SpotlightIndexer.refreshAndWait`).
    init(
        reindexAll: @escaping @Sendable () async -> Void, reindex: @escaping @Sendable (Set<UUID>) async -> Void
    ) {
        self.reindexAll = reindexAll
        self.reindex = reindex
    }

    func searchableIndex(
        _ searchableIndex: CSSearchableIndex,
        reindexAllSearchableItemsWithAcknowledgementHandler acknowledgementHandler: @escaping () -> Void
    ) {
        handleReindexAll(acknowledge: Acknowledgement(acknowledgementHandler))
    }

    func searchableIndex(
        _ searchableIndex: CSSearchableIndex, reindexSearchableItemsWithIdentifiers identifiers: [String],
        acknowledgementHandler: @escaping () -> Void
    ) {
        handleReindex(identifiers: identifiers, acknowledge: Acknowledgement(acknowledgementHandler))
    }

    /// The work of "reindex all": the full pass, then the acknowledgement. For tests, which call it directly.
    @discardableResult
    func handleReindexAll(acknowledge: Acknowledgement) -> Task<Void, Never> {
        let reindexAll = reindexAll
        return Task {
            await reindexAll()
            acknowledge.call()
        }
    }

    /// The work of "reindex these": the refresh of the identifiers that are `instanceID`s, then the acknowledgement.
    @discardableResult
    func handleReindex(identifiers: [String], acknowledge: Acknowledgement) -> Task<Void, Never> {
        let reindex = reindex
        let ids = Set(identifiers.compactMap(UUID.init(uuidString:)))
        return Task {
            await reindex(ids)
            acknowledge.call()
        }
    }

    /// The system's acknowledgement handler, called once from another task.
    struct Acknowledgement: @unchecked Sendable {
        // Called exactly once, after the pass; the system's block may be called from any thread.
        private let handler: () -> Void

        init(_ handler: @escaping () -> Void) {
            self.handler = handler
        }

        func call() { handler() }
    }
}
