import CoreSpotlight
import DokumentumKit
import DokumentumTestSupport
import Foundation
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import Dokumentum

/// `SystemSpotlightIndex` at the object level (pklnx/dokumentum-legacy#13, part 2; plan §1, §4, N8): the `CSSearchableItem` it builds for a
/// `SpotlightItem`, the framework's constants the app writes out, the client state an abandoned batch ends with, and the
/// re-index delegate's acknowledgement. **No test here creates a `CSSearchableIndex` or calls one**: the objects are
/// built and read, never indexed. This file and the adapter are the only ones that import CoreSpotlight
/// (`check-project.py`).
struct SystemSpotlightIndexMappingTests {
    static let thumbnail = Data([0xFF, 0xD8, 0xFF, 0xE0])

    static func item(text: String = "Autohaus Müller, Inspektion") -> SpotlightItem {
        SpotlightItem(
            SpotlightDocument(
                instanceID: UUID(uuidString: "5EED0000-0000-4000-8000-000000000008")!, title: "Golf inspection",
                correspondent: "Autohaus", documentType: "Invoice", tagPaths: ["Auto › Golf"],
                documentDate: Date(timeIntervalSinceReferenceDate: 790_000_000),
                createdAt: Date(timeIntervalSinceReferenceDate: 791_000_000),
                modifiedAt: Date(timeIntervalSinceReferenceDate: 792_000_000), isInbox: false),
            text: text, thumbnail: thumbnail,
            strings: .init(untitledTitle: "Untitled document", locale: Locale(identifier: "en_US")))
    }

    /// Every attribute of the plan's §1, `distantFuture`, the one domain, and the description is the item's (correspondent
    /// · type · date), never the text, which is searchable only.
    @Test func theSearchableItemHasEveryAttribute() throws {
        let item = Self.item()
        let searchable = SystemSpotlightIndex.searchableItem(item)
        #expect(searchable.uniqueIdentifier == "5EED0000-0000-4000-8000-000000000008")
        #expect(searchable.domainIdentifier == "documents")
        #expect(searchable.expirationDate == .distantFuture)
        let attributes = searchable.attributeSet
        #expect(attributes.contentType == UTType.pdf.identifier)
        #expect(attributes.title == "Golf inspection")
        #expect(attributes.contentDescription == item.contentDescription)
        #expect(attributes.contentDescription?.contains("Autohaus Müller") == false, "no text of the document")
        #expect(attributes.contentDescription?.hasPrefix("Autohaus · Invoice · ") == true)
        #expect(attributes.keywords == ["Autohaus", "Invoice", "Auto › Golf"])
        #expect(attributes.textContent == "Autohaus Müller, Inspektion")
        #expect(attributes.contentCreationDate == item.contentCreationDate)
        #expect(attributes.addedDate == item.addedDate)
        #expect(attributes.contentModificationDate == item.contentModificationDate)
        #expect(attributes.thumbnailData == Self.thumbnail)
    }

    /// No text: no `textContent` at all, and still no description from elsewhere.
    @Test func aDocumentWithoutTextHasNoTextContent() {
        let searchable = SystemSpotlightIndex.searchableItem(Self.item(text: ""))
        #expect(searchable.attributeSet.textContent == nil)
        #expect(searchable.expirationDate == .distantFuture)
    }

    /// The values `SpotlightContinuation` and the Info.plists write out are the framework's.
    @Test func theContinuationsConstantsAreTheFrameworks() {
        #expect(SpotlightContinuation.activityType == CSSearchableItemActionType)
        #expect(SpotlightContinuation.identifierKey == CSSearchableItemActivityIdentifier)
        #expect(SpotlightItem.domain == SystemSpotlightIndex.indexName)
    }

    /// An abandoned batch ends with an expected client state no batch ever writes, a new one each time.
    @Test func anAbandonedBatchExpectsAStateThatCannotMatch() {
        let first = SystemSpotlightIndex.unmatchableClientState()
        let second = SystemSpotlightIndex.unmatchableClientState()
        #expect(first != second)
        let written = SpotlightState(storeIdentity: "x", formatVersion: 1, localeIdentifier: "en").nextClientState
        #expect(first != written)
        #expect(String(decoding: first, as: UTF8.self).hasPrefix("abandoned/"))
    }

    // MARK: The re-index delegate (N8)

    final class Count: Sendable {
        private let value = Mutex(0)
        var count: Int { value.withLock { $0 } }
        func add() { value.withLock { $0 += 1 } }
    }

    final class Received: Sendable {
        private let value = Mutex<Set<UUID>>([])
        var ids: Set<UUID> { value.withLock { $0 } }
        func set(_ ids: Set<UUID>) { value.withLock { $0 = ids } }
    }

    /// "Reindex all": the acknowledgement comes only after the indexer's pass has returned (its state written), never
    /// while it is held.
    @Test func reindexAllIsAcknowledgedOnlyAfterThePass() async {
        let held = Checkpoint()
        defer { held.release() }
        let acknowledged = Count()
        let passes = Count()
        let delegate = SpotlightReindexDelegate(
            reindexAll: {
                await held.pass()
                passes.add()
            }, reindex: { _ in })
        let task = delegate.handleReindexAll(acknowledge: .init { acknowledged.add() })
        await held.reached()
        #expect(acknowledged.count == 0, "acknowledged while the pass is still running")
        held.release()
        await task.value
        #expect(passes.count == 1)
        #expect(acknowledged.count == 1)
    }

    /// "Reindex these": the identifiers that are `instanceID`s reach the refresh, and the acknowledgement follows it.
    @Test func reindexOfIdentifiersIsAcknowledgedAfterTheRefresh() async {
        let held = Checkpoint()
        defer { held.release() }
        let acknowledged = Count()
        let received = Received()
        let delegate = SpotlightReindexDelegate(
            reindexAll: {},
            reindex: { ids in
                received.set(ids)
                await held.pass()
            })
        let id = UUID()
        let task = delegate.handleReindex(
            identifiers: [id.uuidString, "not an id"],
            acknowledge: .init {
                acknowledged.add()
            })
        await held.reached()
        #expect(acknowledged.count == 0)
        #expect(received.ids == [id])
        held.release()
        await task.value
        #expect(acknowledged.count == 1)
    }
}
