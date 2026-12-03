import CoreGraphics
import DokumentumKit
import Foundation
import SwiftData

/// The library on the store (plan of pklnx/dokumentum-legacy#3, part 2): the app's `LibrarySource` from part 2 on. It reads the
/// documents only through `DocumentListQuery` (no text, no PDF, no thumbnail) and the metadata through light
/// fetches, and maps them with `LibraryMapping`. The PDF of the open document comes from `DocumentFileLoader`,
/// a row's thumbnail from `ThumbnailLoader` (pklnx/dokumentum-legacy#6, part 4), its due-date suggestion from `DocumentTextLoader` (pklnx/dokumentum-legacy#12,
/// part 2b), all off the main actor.
///
/// **Changes:** `changes` fires at once after any context of this container saves (`ModelContext.didSave`), so a
/// local edit, trash move or import shows without delay. It also fires for every element of `storeChanges`: the
/// app passes a stream of its shared `StoreChangeObserver` (pklnx/dokumentum-legacy#30), which adds what arrives without a context of
/// the app, the remote changes the CloudKit mirroring saves into the store (`NSPersistentStoreRemoteChange`) and
/// the end of each CloudKit import (through `RepairScheduler`), debounced (plan of pklnx/dokumentum-legacy#3, part 5). That observer
/// sees local saves too, so a local save reads the library once more after the debounce; a read is light.
public final class StoreLibrarySource: Sendable {
    public let container: ModelContainer
    /// Fires after a save or a store change; a burst leaves one pending event.
    public let changes: AsyncStream<Void>
    private let loader: DocumentFileLoader
    private let thumbnails: ThumbnailLoader
    private let texts: DocumentTextLoader
    private let observation: SaveObservation
    /// Forwards `storeChanges` into `changes`; cancelled when `changes` ends or the source goes away.
    private let forwarding: Task<Void, Never>?

    /// - Parameter storeChanges: the debounced store changes of the app's `StoreChangeObserver`; `nil` for a
    ///   source that follows its own saves only (tests, in-memory stores).
    public init(container: ModelContainer, storeChanges: AsyncStream<Void>? = nil) {
        self.container = container
        loader = DocumentFileLoader(container: container)
        thumbnails = ThumbnailLoader(container: container)
        texts = DocumentTextLoader(container: container)
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        self.changes = changes
        let observation = SaveObservation(container: container) { continuation.yield() }
        self.observation = observation
        let forwarding = storeChanges.map { storeChanges in
            Task {
                for await _ in storeChanges { continuation.yield() }
            }
        }
        self.forwarding = forwarding
        continuation.onTermination = { _ in
            observation.cancel()
            forwarding?.cancel()
        }
    }

    deinit { forwarding?.cancel() }

    /// Everything the sidebar and the list show, read from the main context.
    @MainActor
    public func snapshot() -> LibrarySnapshot {
        do {
            return try Self.read(in: container.mainContext, includingSavedViews: true)
        } catch {
            Log.store.error("Could not read the library: \(Log.code(of: error), privacy: .public)")
            return .empty
        }
    }

    /// The PDF of one document, off the main actor.
    public func loadPDF(instanceID: UUID) async -> PDFLoadState {
        await loader.load(instanceID: instanceID)
    }

    /// The thumbnail of one document's list row, off the main actor; `nil` while it has none.
    public func loadThumbnail(instanceID: UUID) async -> CGImage? {
        await thumbnails.image(for: instanceID)
    }

    /// The due-date suggestion in one document's text (pklnx/dokumentum-legacy#12, part 2b), off the main actor (`DocumentTextLoader`).
    public func loadDeadlineSuggestion(instanceID: UUID, today: DeadlineDay) async -> DueDateCandidate? {
        await texts.deadlineSuggestion(instanceID: instanceID, today: today)
    }

    /// The library in `context`: the list query's rows (trashed ones included) and every tag, correspondent
    /// and type, tombstones included, so references to tombstones can be followed (`LibraryMapping`); of metadata
    /// copies the pick (`metadata(in:)`, pklnx/dokumentum-legacy#331). **One row per
    /// `instanceID`**: `DocumentCopies.collapse` keeps the pick of the union of `.all` and `.trash` before the
    /// mapping (pklnx/dokumentum-legacy#344), so a document with copies shows once, the copy modified last, on every device; the mapping
    /// itself stays one to one. With
    /// `includingSavedViews`, also the saved views (pklnx/dokumentum-legacy#15, part 4): the sidebar's read; the search's and the intents'
    /// readers need none.
    public static func read(in context: ModelContext, includingSavedViews: Bool = false) throws -> LibrarySnapshot {
        let documents = DocumentCopies.collapse(
            try DocumentListQuery.fetch(.all, in: context) + DocumentListQuery.fetch(.trash, in: context))
        return LibraryMapping.snapshot(
            documents: documents, metadata: try metadata(in: context),
            savedViews: includingSavedViews ? try savedViews(in: context) : [])
    }

    /// Every saved view's stored values, copies included (`LibraryMapping` keeps one per `instanceID`).
    public static func savedViews(in context: ModelContext) throws -> [SavedViewSummary] {
        try context.fetch(FetchDescriptor<SavedView>()).map { view in
            SavedViewSummary(
                id: view.id, instanceID: view.instanceID, createdAt: view.createdAt, name: view.name,
                sortOrder: view.sortOrder, filter: view.filter)
        }
    }

    /// Every tag, correspondent and document type as the repair sees them, without their documents: **one per
    /// `instanceID`, the pick** (`MetadataCopies.picks`, pklnx/dokumentum-legacy#331), tombstone or not, so liveness is read from the pick.
    /// The sidebar (`LibraryMapping`), `TagTree`, the search's and Spotlight's metadata, the saved views' chips and the
    /// editor's tag removal all name the pick, the copy the repair and matching meet, on every device.
    public static func metadata(in context: ModelContext) throws -> [MetadataSnapshot] {
        var tags = FetchDescriptor<Tag>()
        tags.relationshipKeyPathsForPrefetching = [\.parent]
        let tagSnapshots = MetadataCopies.picks(try context.fetch(tags)).map { tag in
            MetadataSnapshot(
                kind: .tag, instanceID: tag.instanceID, id: tag.id, createdAt: tag.createdAt, mergedAt: tag.mergedAt,
                name: tag.name, parentInstanceID: tag.parent?.instanceID, mergedIntoID: tag.mergedIntoID)
        }
        let correspondents = MetadataCopies.picks(try context.fetch(FetchDescriptor<Correspondent>())).map { record in
            MetadataSnapshot(
                kind: .correspondent, instanceID: record.instanceID, id: record.id, createdAt: record.createdAt,
                mergedAt: record.mergedAt, name: record.name, mergedIntoID: record.mergedIntoID)
        }
        let types = MetadataCopies.picks(try context.fetch(FetchDescriptor<DocumentType>())).map { record in
            MetadataSnapshot(
                kind: .documentType, instanceID: record.instanceID, id: record.id, createdAt: record.createdAt,
                mergedAt: record.mergedAt, name: record.name, mergedIntoID: record.mergedIntoID)
        }
        return tagSnapshots + correspondents + types
    }
}

extension StoreLibrarySource {
    /// The rule of the live pick of `kind` with `instanceID` in `context`, for the rule sheet (pklnx/dokumentum-legacy#10, part 2); `nil`
    /// when there is no live unique pick (`MatchingRuleEditor.live`).
    public static func matchingRule(of kind: MetadataKind, _ instanceID: UUID, in context: ModelContext) throws
        -> MatchingRuleValue?
    {
        try MatchingRuleEditor.live(kind, instanceID, in: context).map {
            MatchingRuleValue(mode: $0.matchMode, pattern: $0.matchPattern)
        }
    }
}

/// Calls `onSave` after every save of a context of one container, until cancelled or released. `onSave` runs
/// synchronously on the saving thread, inside `save()`.
final class SaveObservation: Sendable {
    private let token: Token

    init(container: ModelContainer, onSave: @escaping @Sendable () -> Void) {
        let container = ObjectIdentifier(container)
        token = Token(
            NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) {
                notification in
                guard let context = notification.object as? ModelContext,
                    ObjectIdentifier(context.container) == container
                else { return }
                onSave()
            })
    }

    func cancel() { token.remove() }

    deinit { token.remove() }

    /// The observer token; removing it twice does nothing.
    private final class Token: @unchecked Sendable {
        // Guarded by `lock`.
        private var observer: (any NSObjectProtocol)?
        private let lock = NSLock()

        init(_ observer: any NSObjectProtocol) { self.observer = observer }

        func remove() {
            let observer = lock.withLock {
                defer { self.observer = nil }
                return self.observer
            }
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
