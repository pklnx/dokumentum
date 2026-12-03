import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

// The dedupe's store tools (#32, part 3b, pklnx/dokumentum-legacy#362): rows of one `id` written field by field, so a test knows which row
// the planner keeps, and one run of the repair with pass 6 on the test's thread.

/// The time of every dedupe run in these tests.
let dedupeTime = Date(timeIntervalSinceReferenceDate: 840_000_000)
/// The date every row is created and modified at, unless a test says otherwise.
let dedupeStart = Date(timeIntervalSinceReferenceDate: 830_000_000)

/// The instance numbers of the dedupe tests, as `instanceID`s: `instance(1)` sorts before `instance(2)`.
func instance(_ number: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-4000-9000-%012d", number))!
}

/// One row of a group. The defaults give a `done` importer copy with a file whose data holds `fileSize` bytes, a
/// thumbnail and a text: two such rows of one `id` differ only in the token, and the one with the larger token goes.
struct DedupeSpec {
    var name: String
    var instance = 1
    var token: Int?
    var createdAt = dedupeStart
    var modifiedAt = dedupeStart
    var contentHash = "hash-1"
    var originalFileName = "Brief.pdf"
    var sourceRaw = "file"
    var stateRaw = "done"
    var textSourceRaw = ""
    var pageCount = 1
    var title = "Brief"
    var notes = ""
    var deletedAt: Date?
    var tags: [String] = []
    var correspondent: String?
    var documentType: String?
    var file = true
    var pdf = Data(repeating: 7, count: 3_000)
    /// `pdf.count` unless set.
    var fileSize: Int?
    var thumbnail = true
    var text = true
    var extractedText = "Text"
    var deadlineDay = ""

    init(_ name: String, instance: Int = 1, token: Int?) {
        self.name = name
        self.instance = instance
        self.token = token
    }

    func with(_ change: (inout DedupeSpec) -> Void) -> DedupeSpec {
        var copy = self
        change(&copy)
        return copy
    }
}

/// A store on disk for one dedupe test. `remove()` in a `defer`.
final class DedupeStoreFixture: Sendable {
    let store: TemporaryStore
    var container: ModelContainer { store.container }

    init() throws {
        store = try TemporaryStore()
    }

    func remove() { store.remove() }

    /// Writes the rows of one group (one `id`), each in a save of its own, in the order given. Tags and correspondents
    /// are made by name the first time they are named (their `instanceID` is the name's `uuid` of `MetadataNames`).
    /// Returns the rows' identifiers by name. With `inOneSave`, every row is written in one context and one save (a
    /// test that waits for the store's change notification waits for one).
    @discardableResult
    func insert(
        _ specs: [DedupeSpec], id: UUID = UUID(), inOneSave: Bool = false
    ) throws -> [String: PersistentIdentifier] {
        var keys: [String: PersistentIdentifier] = [:]
        let shared = inOneSave ? ModelContext(container) : nil
        var pending: [(String, Document)] = []
        for spec in specs {
            let context = shared ?? ModelContext(container)
            let document = Document(title: spec.title, createdAt: spec.createdAt)
            document.id = id
            document.instanceID = instance(spec.instance)
            document.tiebreaker = spec.token.map(copyToken)
            document.modifiedAt = spec.modifiedAt
            document.documentDate = dedupeStart
            document.contentHash = spec.contentHash
            document.originalFileName = spec.originalFileName
            document.sourceRaw = spec.sourceRaw
            document.processingStateRaw = spec.stateRaw
            document.textSourceRaw = spec.textSourceRaw
            document.pageCount = spec.pageCount
            document.notes = spec.notes
            document.deletedAt = spec.deletedAt
            document.deadlineDay = spec.deadlineDay
            document.fileSize = spec.fileSize ?? spec.pdf.count
            context.insert(document)
            document.tags = try spec.tags.map { try Self.tag($0, in: context) }
            document.correspondent = try spec.correspondent.map { try Self.correspondent($0, in: context) }
            document.documentType = try spec.documentType.map { try Self.documentType($0, in: context) }
            if spec.file {
                let record = DocumentFile(documentID: id, pdfData: spec.pdf, createdAt: spec.createdAt)
                context.insert(record)
                document.file = record
            }
            if spec.thumbnail {
                let record = DocumentThumbnail(documentID: id, imageData: Data(count: 100), createdAt: spec.createdAt)
                context.insert(record)
                document.thumbnail = record
            }
            if spec.text {
                let record = DocumentText(documentID: id, extractedText: spec.extractedText, createdAt: spec.createdAt)
                context.insert(record)
                document.text = record
            }
            if shared == nil {
                try context.save()
                keys[spec.name] = document.persistentModelID
            } else {
                pending.append((spec.name, document))
            }
        }
        if let shared {
            try shared.save()
            for (name, document) in pending { keys[name] = document.persistentModelID }
        }
        return keys
    }

    /// The tag named `name`, made once with `MetadataNames.instanceID(name)`.
    static func tag(_ name: String, in context: ModelContext) throws -> DokumentumCore.Tag {
        let instanceID = MetadataNames.instanceID(name)
        if let tag = try context.fetch(FetchDescriptor<DokumentumCore.Tag>()).first(where: {
            $0.instanceID == instanceID
        }) {
            return tag
        }
        let tag = DokumentumCore.Tag(name: name, createdAt: dedupeStart)
        tag.instanceID = instanceID
        context.insert(tag)
        return tag
    }

    static func correspondent(_ name: String, in context: ModelContext) throws -> Correspondent {
        let instanceID = MetadataNames.instanceID(name)
        if let record = try context.fetch(FetchDescriptor<Correspondent>()).first(where: {
            $0.instanceID == instanceID
        }) {
            return record
        }
        let record = Correspondent(name: name, createdAt: dedupeStart)
        record.instanceID = instanceID
        context.insert(record)
        return record
    }

    static func documentType(_ name: String, in context: ModelContext) throws -> DocumentType {
        let instanceID = MetadataNames.instanceID(name)
        if let record = try context.fetch(FetchDescriptor<DocumentType>()).first(where: {
            $0.instanceID == instanceID
        }) {
            return record
        }
        let record = DocumentType(name: name, createdAt: dedupeStart)
        record.instanceID = instanceID
        context.insert(record)
        return record
    }

    /// One repair run with pass 6, synchronous on the caller's thread, at `now`, with `sightings` (none by default:
    /// every run is a first sighting).
    func run(
        _ gate: DedupeGate = DedupeGate(mode: .noGate), now: Date = dedupeTime, sightings: DedupeSightings? = nil,
        hasCompletedImport: Bool = true, hooks: DedupePass.Hooks = .init(),
        afterPlanning: @escaping RepairRun.AfterPlanning = { _, _ in },
        beforeCheck: @escaping RepairRun.BeforeCheck = { _ in }
    ) throws -> RepairReport {
        try RepairRun.perform(
            in: container, now: now, hasCompletedImport: hasCompletedImport, dedupe: gate, sightings: sightings,
            dedupeHooks: hooks, afterPlanning: afterPlanning, beforeCheck: beforeCheck)
    }

    /// Every document row's whole state, by identifier, read in a fresh context.
    func states() throws -> [PersistentIdentifier: RowState] {
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<Document>()
        descriptor.relationshipKeyPathsForPrefetching = [\.correspondent, \.documentType, \.tags]
        return Dictionary(
            uniqueKeysWithValues: try context.fetch(descriptor).map { ($0.persistentModelID, RowState.capture($0)) })
    }

    /// The identifiers of the document rows in the store.
    func keys() throws -> Set<PersistentIdentifier> { Set(try states().keys) }

    /// The number of file, thumbnail and text rows, linked or not.
    func blobCounts() throws -> [Int] {
        let context = ModelContext(container)
        return [
            try context.fetchCount(FetchDescriptor<DocumentFile>()),
            try context.fetchCount(FetchDescriptor<DocumentThumbnail>()),
            try context.fetchCount(FetchDescriptor<DocumentText>()),
        ]
    }

    /// Changes the row `key` in a fresh context and saves.
    func edit(_ key: PersistentIdentifier, _ change: (Document, ModelContext) throws -> Void) throws {
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.persistentModelID == key })
        descriptor.fetchLimit = 1
        let document = try #require(try context.fetch(descriptor).first)
        try change(document, context)
        try context.save()
    }
}

/// Stable `instanceID`s for metadata named in a test.
enum MetadataNames {
    static func instanceID(_ name: String) -> UUID {
        // Up to six bytes of the name, so a test's short names stay apart.
        let hex = Array(name.utf8.prefix(6)).map { String(format: "%02x", $0) }.joined()
        return UUID(uuidString: "00000000-0000-4000-a000-" + String(repeating: "0", count: 12 - hex.count) + hex)!
    }
}
