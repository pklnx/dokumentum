import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

// The trash purge's tools (pklnx/dokumentum-legacy#16, part 1b): a store on disk with trashed documents and their blobs, sightings in a
// defaults suite of the test's own, and a fixed clock. Every purge test runs at fixed instants.

/// The instant the purge tests trash at.
let purgeStart = Date(timeIntervalSinceReferenceDate: 830_000_000)
let purgeDay: TimeInterval = 86_400
/// 40 days after `purgeStart`: a document trashed and first seen at `purgeStart` is due (37 days).
let purgeDue = purgeStart.addingTimeInterval(40 * purgeDay)

/// A store on disk for one purge test, with the sightings' suite it made. `remove()` in a `defer`.
final class PurgeStore: Sendable {
    let store: TemporaryStore
    let suite = TestDefaultsSuite(topic: "TrashSightings")

    var container: ModelContainer { store.container }
    var sightings: TrashSightings { TrashSightings(defaultsSuite: suite.name) }

    init() throws {
        store = try TemporaryStore()
    }

    func remove() {
        store.remove()
        suite.remove()
    }

    /// Inserts one document with a linked file, thumbnail and text (as the importer does), trashed at `deletedAt`
    /// if given, and returns its identifier. `instanceID` makes a copy of another document.
    @discardableResult
    func insert(
        title: String = "Document", created: Date = purgeStart, deletedAt: Date? = nil, instanceID: UUID? = nil,
        blobs: Bool = true
    ) throws -> PersistentIdentifier {
        let context = ModelContext(container)
        let document = Document(title: title, createdAt: created)
        if let instanceID { document.instanceID = instanceID }
        document.deletedAt = deletedAt
        context.insert(document)
        if blobs {
            let file = DocumentFile(documentID: document.id, pdfData: Data(count: 2_000), createdAt: created)
            let thumbnail = DocumentThumbnail(documentID: document.id, imageData: Data(count: 200), createdAt: created)
            let text = DocumentText(documentID: document.id, extractedText: "text", createdAt: created)
            context.insert(file)
            context.insert(thumbnail)
            context.insert(text)
            (document.file, document.thumbnail, document.text) = (file, thumbnail, text)
        }
        try context.save()
        return document.persistentModelID
    }

    /// Records this device's sighting of every trashed document at `seen` (as a run at that time would).
    func see(at seen: Date) throws {
        let documents = try ModelContext(container).fetch(FetchDescriptor<Document>())
        var all = sightings.all
        for document in documents {
            guard let deletedAt = document.deletedAt else { continue }
            all[TrashSighting.Key(instanceID: document.instanceID, deletedAt: deletedAt)] = seen
        }
        sightings.replace(with: all)
    }

    /// One run through `TrashPurge.perform`, on the caller's thread.
    func perform(
        at now: Date = purgeDue, mode: TrashPurgeMode = .noGate, lastImportStart: Date? = nil,
        retention: TrashRetention = .standard, hooks: TrashPurge.Hooks = .init()
    ) throws -> TrashPurgeReport {
        try TrashPurge.perform(
            in: container, now: now, mode: mode, lastImportStart: lastImportStart, retention: retention,
            sightings: sightings, hooks: hooks)
    }

    /// One run through the actor, as the scheduler makes it.
    func run(at now: Date = purgeDue, mode: TrashPurgeMode = .noGate, hooks: TrashPurge.Hooks = .init()) async throws
        -> TrashPurgeReport
    {
        try #require(
            await TrashPurger(container: container, sightings: sightings, now: { now }, hooks: hooks).run(
                mode: mode, lastImportStart: nil))
    }

    /// The documents in the store: identifier, `instanceID`, title and whether trashed.
    func documents() throws -> [PersistentIdentifier: (instanceID: UUID, title: String, trashed: Bool)] {
        var rows: [PersistentIdentifier: (UUID, String, Bool)] = [:]
        for document in try ModelContext(container).fetch(FetchDescriptor<Document>()) {
            rows[document.persistentModelID] = (document.instanceID, document.title, document.deletedAt != nil)
        }
        return rows
    }

    /// How many files, thumbnails and texts the store holds, linked or not.
    func blobCounts() throws -> [Int] {
        let context = ModelContext(container)
        return [
            try context.fetchCount(FetchDescriptor<DocumentFile>()),
            try context.fetchCount(FetchDescriptor<DocumentThumbnail>()),
            try context.fetchCount(FetchDescriptor<DocumentText>()),
        ]
    }

    /// Writes `change` to the document `id` in a context of its own and saves: another device's import, a restore.
    func write(_ id: PersistentIdentifier, _ change: (Document) -> Void) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.persistentModelID == id })
        descriptor.fetchLimit = 1
        let document = try #require(try context.fetch(descriptor).first)
        change(document)
        try context.save()
    }
}

/// A count of hook calls, for a `@Sendable` hook.
final class HookCount: Sendable {
    private let calls = Mutex<[[PersistentIdentifier]]>([])

    var all: [[PersistentIdentifier]] { calls.withLock { $0 } }

    func record(_ ids: [PersistentIdentifier]) {
        calls.withLock { $0.append(ids) }
    }
}

/// What the purge does to these documents once they are due, on this device or arriving from the other: each is
/// trashed 40 days before `now` (one save, unless already trashed then) and first seen then, and one purge run deletes
/// them. For the readers' tests
/// (Spotlight, search, matching), which use their own stores.
@discardableResult
func purgeAsDue(_ instanceIDs: Set<UUID>, in container: ModelContainer, now: Date) throws -> TrashPurgeReport {
    let deletedAt = now.addingTimeInterval(-40 * purgeDay)
    let context = ModelContext(container)
    context.autosaveEnabled = false
    let ids = Array(instanceIDs)
    let documents = try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { ids.contains($0.instanceID) }))
    for document in documents where document.deletedAt != deletedAt {
        document.deletedAt = deletedAt
        document.touch(deletedAt)
    }
    if context.hasChanges { try context.save() }
    let suite = TestDefaultsSuite(topic: "TrashSightings")
    defer { suite.remove() }
    let sightings = TrashSightings(defaultsSuite: suite.name)
    sightings.replace(
        with: Dictionary(
            documents.map { (TrashSighting.Key(instanceID: $0.instanceID, deletedAt: deletedAt), deletedAt) },
            uniquingKeysWith: min))
    let report = try TrashPurge.perform(
        in: container, now: now, mode: .noGate, lastImportStart: nil, retention: .standard, sightings: sightings)
    #expect(report.deleted == documents.count, "\(report)")
    return report
}
