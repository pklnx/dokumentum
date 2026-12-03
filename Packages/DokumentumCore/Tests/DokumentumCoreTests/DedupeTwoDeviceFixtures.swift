import CoreData
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

// The two-device simulation of the dedupe (#32, part 3d, pklnx/dokumentum-legacy#364; `sync-repair.md`, "The two-device simulation"): two
// stores on disk, each with its own clock, sightings, import start and `hasCompletedImport`, and a simulated cloud
// between them that carries records by record name. `DedupeTwoDeviceTests` holds the cases.
//
// - **Record names** are given the first time the harness sees a row (after every local write and import, before every
//   run): a document `A-1`, `A-2`, … in the order of its `instanceID` and token, a file, thumbnail or text after its
//   document (`A-1.file`), a tag, correspondent or type by its kind and `instanceID` (`A-tag:<instanceID>`). The names
//   live outside the stores, one map per device, because copies share an `instanceID`.
// - **The full view** is the truth at write time: every document any device wrote, in the last version written, rows
//   deleted before they were ever exported and edits a delete later overrode included. The oracle judges the union of
//   both devices' dedupe deletes against it (`DedupeInvariants`).
// - **The cloud** keeps the last record of each name and the deleted names. A delete is final: an update for a deleted
//   name is dropped and its device receives the delete.
// - **Links** to a record not yet received read `nil` and are filled in when it arrives; a link to a record deleted at
//   the cloud reads `nil` for good. Either way the device's record keeps the link as received, so it sends nothing
//   back.

// MARK: Off the cooperative pool

/// Runs every case of the suite on a few threads of its own, outside the cooperative pool (pklnx/dokumentum-legacy#164; `testing.md`, "Tests
/// never block a thread of the cooperative pool"). A case does seconds of synchronous store work between its
/// suspension points. On the pool, about a hundred such cases in parallel held every pool thread long enough that other
/// suites' safety nets and scheduler wake-ups waited past their 30 s (the pre-merge gate's macOS run of pklnx/dokumentum-legacy#407).
/// Here they share `threads` serial executors in turn, so at most that many CPUs go to the suite and the pool stays free.
struct OffThePool: SuiteTrait, TestTrait, TestScoping {
    /// The number of threads the suite's cases share.
    static let threads = 3
    private static let executors = (0..<threads).map { TestSupport.OwnThreadExecutor(name: "DedupeTwoDevice-\($0)") }
    private static let next = Mutex(0)

    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        guard testCase != nil else { return try await function() }
        let index = Self.next.withLock { value in
            defer { value += 1 }
            return value % Self.threads
        }
        try await withTaskExecutorPreference(Self.executors[index]) { try await function() }
    }
}

extension Trait where Self == OffThePool {
    /// Every case of the suite off the cooperative pool (`OffThePool`).
    static var offThePool: Self { OffThePool() }
}

// MARK: Records

/// One field of a simulated record.
enum SimulatedValue: Hashable, Sendable {
    case string(String)
    case int(Int)
    case bool(Bool)
    case date(Date?)
    case uuid(UUID?)
    case data(Data?)
    /// A to-one relationship, by record name.
    case link(String?)
    /// A to-many relationship, by record names.
    case links(Set<String>)
}

/// The entities the simulation carries: every one of the schema but `SavedView`.
enum SimulatedEntity: String, CaseIterable, Hashable, Sendable {
    case document = "Document"
    case file = "DocumentFile"
    case thumbnail = "DocumentThumbnail"
    case text = "DocumentText"
    case tag = "Tag"
    case correspondent = "Correspondent"
    case documentType = "DocumentType"

    /// The inverse relationships a record leaves out: SwiftData sets them from the other side (a document's tags,
    /// correspondent, type and blobs; a tag's parent).
    static let inverses: [String: Set<String>] = [
        "Document": [],
        "DocumentFile": ["document"],
        "DocumentThumbnail": ["document"],
        "DocumentText": ["document"],
        "Tag": ["children", "documents"],
        "Correspondent": ["documents"],
        "DocumentType": ["documents"],
    ]
}

/// One record: every attribute and every relationship of its entity except the inverses, links as record names.
struct SimulatedRecord: Hashable, Sendable {
    var entity: SimulatedEntity
    var fields: [String: SimulatedValue]

    /// The link fields and their targets, a to-one link as a set of at most one name.
    var links: [String: Set<String>] {
        var links: [String: Set<String>] = [:]
        for (field, value) in fields {
            switch value {
            case .link(let target): links[field] = target.map { [$0] } ?? []
            case .links(let targets): links[field] = targets
            default: break
            }
        }
        return links
    }
}

struct SimulationError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

/// Encodes a row into a record and writes a record's attributes into a row. Every field is named here, so a field the
/// codec forgets is missing from the record (`DedupeTwoDeviceTests.h1EveryFieldIsCarried`).
enum SimulatedCodec {
    typealias Name = (PersistentIdentifier) -> String?

    static func record(of document: Document, name: Name) -> SimulatedRecord {
        SimulatedRecord(
            entity: .document,
            fields: [
                "id": .uuid(document.id), "instanceID": .uuid(document.instanceID), "title": .string(document.title),
                "createdAt": .date(document.createdAt), "modifiedAt": .date(document.modifiedAt),
                "documentDate": .date(document.documentDate), "isInbox": .bool(document.isInbox),
                "pageCount": .int(document.pageCount), "fileSize": .int(document.fileSize),
                "textSourceRaw": .string(document.textSourceRaw),
                "processingStateRaw": .string(document.processingStateRaw),
                "processingDeviceID": .string(document.processingDeviceID),
                "processingClaimedAt": .date(document.processingClaimedAt),
                "contentHash": .string(document.contentHash), "originalFileName": .string(document.originalFileName),
                "sourceRaw": .string(document.sourceRaw), "deletedAt": .date(document.deletedAt),
                "deadlineDay": .string(document.deadlineDay), "deadlineLabel": .string(document.deadlineLabel),
                "deadlineSetAt": .date(document.deadlineSetAt), "deadlineDoneAt": .date(document.deadlineDoneAt),
                "deadlineDismissedDay": .string(document.deadlineDismissedDay), "notes": .string(document.notes),
                "isFavorite": .bool(document.isFavorite), "archiveSerialNumber": .int(document.archiveSerialNumber),
                "tiebreaker": .uuid(document.tiebreaker),
                "correspondent": .link(document.correspondent.flatMap { name($0.persistentModelID) }),
                "documentType": .link(document.documentType.flatMap { name($0.persistentModelID) }),
                "tags": .links(Set((document.tags ?? []).compactMap { name($0.persistentModelID) })),
                "file": .link(document.file.flatMap { name($0.persistentModelID) }),
                "thumbnail": .link(document.thumbnail.flatMap { name($0.persistentModelID) }),
                "text": .link(document.text.flatMap { name($0.persistentModelID) }),
            ])
    }

    static func record(of file: DocumentFile) -> SimulatedRecord {
        SimulatedRecord(
            entity: .file,
            fields: [
                "id": .uuid(file.id), "instanceID": .uuid(file.instanceID), "createdAt": .date(file.createdAt),
                "documentID": .uuid(file.documentID), "pdfData": .data(file.pdfData),
            ])
    }

    static func record(of thumbnail: DocumentThumbnail) -> SimulatedRecord {
        SimulatedRecord(
            entity: .thumbnail,
            fields: [
                "id": .uuid(thumbnail.id), "instanceID": .uuid(thumbnail.instanceID),
                "createdAt": .date(thumbnail.createdAt), "documentID": .uuid(thumbnail.documentID),
                "imageData": .data(thumbnail.imageData),
            ])
    }

    static func record(of text: DocumentText) -> SimulatedRecord {
        SimulatedRecord(
            entity: .text,
            fields: [
                "id": .uuid(text.id), "instanceID": .uuid(text.instanceID), "createdAt": .date(text.createdAt),
                "documentID": .uuid(text.documentID), "extractedText": .string(text.extractedText),
            ])
    }

    static func record(of tag: DokumentumCore.Tag, name: Name) -> SimulatedRecord {
        SimulatedRecord(
            entity: .tag,
            fields: [
                "id": .uuid(tag.id), "instanceID": .uuid(tag.instanceID), "name": .string(tag.name),
                "colorHex": .string(tag.colorHex), "createdAt": .date(tag.createdAt),
                "mergedIntoID": .uuid(tag.mergedIntoID), "mergedAt": .date(tag.mergedAt),
                "matchModeRaw": .string(tag.matchModeRaw), "matchPattern": .string(tag.matchPattern),
                "tiebreaker": .uuid(tag.tiebreaker), "parent": .link(tag.parent.flatMap { name($0.persistentModelID) }),
            ])
    }

    static func record(of correspondent: Correspondent) -> SimulatedRecord {
        SimulatedRecord(
            entity: .correspondent,
            fields: metadataFields(
                id: correspondent.id, instanceID: correspondent.instanceID, name: correspondent.name,
                createdAt: correspondent.createdAt, mergedIntoID: correspondent.mergedIntoID,
                mergedAt: correspondent.mergedAt, matchModeRaw: correspondent.matchModeRaw,
                matchPattern: correspondent.matchPattern, tiebreaker: correspondent.tiebreaker))
    }

    static func record(of type: DocumentType) -> SimulatedRecord {
        SimulatedRecord(
            entity: .documentType,
            fields: metadataFields(
                id: type.id, instanceID: type.instanceID, name: type.name, createdAt: type.createdAt,
                mergedIntoID: type.mergedIntoID, mergedAt: type.mergedAt, matchModeRaw: type.matchModeRaw,
                matchPattern: type.matchPattern, tiebreaker: type.tiebreaker))
    }

    private static func metadataFields(
        id: UUID, instanceID: UUID, name: String, createdAt: Date, mergedIntoID: UUID?, mergedAt: Date?,
        matchModeRaw: String, matchPattern: String, tiebreaker: UUID?
    ) -> [String: SimulatedValue] {
        [
            "id": .uuid(id), "instanceID": .uuid(instanceID), "name": .string(name), "createdAt": .date(createdAt),
            "mergedIntoID": .uuid(mergedIntoID), "mergedAt": .date(mergedAt), "matchModeRaw": .string(matchModeRaw),
            "matchPattern": .string(matchPattern), "tiebreaker": .uuid(tiebreaker),
        ]
    }

    /// A new, unsaved row of the record's entity in `context`, its attributes written.
    static func insert(_ record: SimulatedRecord, into context: ModelContext) throws -> any PersistentModel {
        let row: any PersistentModel
        switch record.entity {
        case .document: row = Document()
        case .file: row = DocumentFile(documentID: nil, pdfData: nil)
        case .thumbnail: row = DocumentThumbnail(documentID: nil, imageData: nil)
        case .text: row = DocumentText(documentID: nil)
        case .tag: row = DokumentumCore.Tag(name: "")
        case .correspondent: row = Correspondent(name: "")
        case .documentType: row = DocumentType(name: "")
        }
        context.insert(row)
        try write(record, into: row)
        return row
    }

    /// Writes every attribute of `record` into `row`; the links are the device's (`SimulatedDevice.apply`).
    static func write(_ record: SimulatedRecord, into row: any PersistentModel) throws {
        let field = Fields(record)
        switch row {
        case let document as Document:
            document.id = try field.uuid("id")
            document.instanceID = try field.uuid("instanceID")
            document.title = try field.string("title")
            document.createdAt = try field.date("createdAt")
            document.modifiedAt = try field.date("modifiedAt")
            document.documentDate = try field.date("documentDate")
            document.isInbox = try field.bool("isInbox")
            document.pageCount = try field.int("pageCount")
            document.fileSize = try field.int("fileSize")
            document.textSourceRaw = try field.string("textSourceRaw")
            document.processingStateRaw = try field.string("processingStateRaw")
            document.processingDeviceID = try field.string("processingDeviceID")
            document.processingClaimedAt = try field.optionalDate("processingClaimedAt")
            document.contentHash = try field.string("contentHash")
            document.originalFileName = try field.string("originalFileName")
            document.sourceRaw = try field.string("sourceRaw")
            document.deletedAt = try field.optionalDate("deletedAt")
            document.deadlineDay = try field.string("deadlineDay")
            document.deadlineLabel = try field.string("deadlineLabel")
            document.deadlineSetAt = try field.optionalDate("deadlineSetAt")
            document.deadlineDoneAt = try field.optionalDate("deadlineDoneAt")
            document.deadlineDismissedDay = try field.string("deadlineDismissedDay")
            document.notes = try field.string("notes")
            document.isFavorite = try field.bool("isFavorite")
            document.archiveSerialNumber = try field.int("archiveSerialNumber")
            document.tiebreaker = try field.optionalUUID("tiebreaker")
        case let file as DocumentFile:
            (file.id, file.instanceID) = (try field.uuid("id"), try field.uuid("instanceID"))
            (file.createdAt, file.documentID) = (try field.date("createdAt"), try field.optionalUUID("documentID"))
            file.pdfData = try field.data("pdfData")
        case let thumbnail as DocumentThumbnail:
            (thumbnail.id, thumbnail.instanceID) = (try field.uuid("id"), try field.uuid("instanceID"))
            thumbnail.createdAt = try field.date("createdAt")
            thumbnail.documentID = try field.optionalUUID("documentID")
            thumbnail.imageData = try field.data("imageData")
        case let text as DocumentText:
            (text.id, text.instanceID) = (try field.uuid("id"), try field.uuid("instanceID"))
            (text.createdAt, text.documentID) = (try field.date("createdAt"), try field.optionalUUID("documentID"))
            text.extractedText = try field.string("extractedText")
        case let tag as DokumentumCore.Tag:
            (tag.id, tag.instanceID, tag.name) = (
                try field.uuid("id"), try field.uuid("instanceID"), try field.string("name")
            )
            (tag.colorHex, tag.createdAt) = (try field.string("colorHex"), try field.date("createdAt"))
            (tag.mergedIntoID, tag.mergedAt) = (
                try field.optionalUUID("mergedIntoID"), try field.optionalDate("mergedAt")
            )
            (tag.matchModeRaw, tag.matchPattern) = (try field.string("matchModeRaw"), try field.string("matchPattern"))
            tag.tiebreaker = try field.optionalUUID("tiebreaker")
        case let record as Correspondent:
            (record.id, record.instanceID) = (try field.uuid("id"), try field.uuid("instanceID"))
            (record.name, record.createdAt) = (try field.string("name"), try field.date("createdAt"))
            record.mergedIntoID = try field.optionalUUID("mergedIntoID")
            record.mergedAt = try field.optionalDate("mergedAt")
            record.matchModeRaw = try field.string("matchModeRaw")
            record.matchPattern = try field.string("matchPattern")
            record.tiebreaker = try field.optionalUUID("tiebreaker")
        case let record as DocumentType:
            (record.id, record.instanceID) = (try field.uuid("id"), try field.uuid("instanceID"))
            (record.name, record.createdAt) = (try field.string("name"), try field.date("createdAt"))
            record.mergedIntoID = try field.optionalUUID("mergedIntoID")
            record.mergedAt = try field.optionalDate("mergedAt")
            record.matchModeRaw = try field.string("matchModeRaw")
            record.matchPattern = try field.string("matchPattern")
            record.tiebreaker = try field.optionalUUID("tiebreaker")
        default:
            throw SimulationError("no codec for \(type(of: row))")
        }
    }

    /// Sets the link `field` of `row` to `targets` (to-one: at most one).
    static func link(_ field: String, of row: any PersistentModel, to targets: [any PersistentModel]) throws {
        switch (row, field) {
        case (let document as Document, "correspondent"): document.correspondent = targets.first as? Correspondent
        case (let document as Document, "documentType"): document.documentType = targets.first as? DocumentType
        case (let document as Document, "tags"): document.tags = targets.compactMap { $0 as? DokumentumCore.Tag }
        case (let document as Document, "file"): document.file = targets.first as? DocumentFile
        case (let document as Document, "thumbnail"): document.thumbnail = targets.first as? DocumentThumbnail
        case (let document as Document, "text"): document.text = targets.first as? DocumentText
        case (let tag as DokumentumCore.Tag, "parent"): tag.parent = targets.first as? DokumentumCore.Tag
        default: throw SimulationError("no link \(field) on \(type(of: row))")
        }
    }

    /// Adds `targets` to the link `field` of `row`: a to-many link keeps what it holds.
    static func add(_ field: String, of row: any PersistentModel, _ targets: [any PersistentModel]) throws {
        if field == "tags", let document = row as? Document {
            document.tags = (document.tags ?? []) + targets.compactMap { $0 as? DokumentumCore.Tag }
        } else {
            try link(field, of: row, to: targets)
        }
    }

    private struct Fields {
        let record: SimulatedRecord
        init(_ record: SimulatedRecord) { self.record = record }

        private func missing(_ key: String) -> SimulationError {
            SimulationError("\(record.entity.rawValue).\(key) is not in the record")
        }
        func string(_ key: String) throws -> String {
            guard case .string(let value)? = record.fields[key] else { throw missing(key) }
            return value
        }
        func int(_ key: String) throws -> Int {
            guard case .int(let value)? = record.fields[key] else { throw missing(key) }
            return value
        }
        func bool(_ key: String) throws -> Bool {
            guard case .bool(let value)? = record.fields[key] else { throw missing(key) }
            return value
        }
        func optionalDate(_ key: String) throws -> Date? {
            guard case .date(let value)? = record.fields[key] else { throw missing(key) }
            return value
        }
        func date(_ key: String) throws -> Date {
            guard let value = try optionalDate(key) else { throw missing(key) }
            return value
        }
        func optionalUUID(_ key: String) throws -> UUID? {
            guard case .uuid(let value)? = record.fields[key] else { throw missing(key) }
            return value
        }
        func uuid(_ key: String) throws -> UUID {
            guard let value = try optionalUUID(key) else { throw missing(key) }
            return value
        }
        func data(_ key: String) throws -> Data? {
            guard case .data(let value)? = record.fields[key] else { throw missing(key) }
            return value
        }
    }
}

// MARK: The cloud

/// Holds back a device's exports or imports by record name: `.nothing`, `.everything`, or chosen names.
struct SimulatedHold {
    let keeps: (String) -> Bool

    static var nothing: SimulatedHold { SimulatedHold { _ in false } }
    static var everything: SimulatedHold { SimulatedHold { _ in true } }
    static func names(_ names: Set<String>) -> SimulatedHold { SimulatedHold { names.contains($0) } }
    /// Holds every name but `names`.
    static func allBut(_ names: Set<String>) -> SimulatedHold { SimulatedHold { !names.contains($0) } }
}

/// The server between the two devices: the last record of each name and the deleted names. **A delete is final**: an
/// update for a deleted name is dropped (`droppedByDelete`) and its device receives the delete. Two updates of one name:
/// the later export replaces the whole record. Each export queues its names for the other device.
final class SimulatedCloud {
    private(set) var records: [String: SimulatedRecord] = [:]
    private(set) var deleted: Set<String> = []
    private var queues: [String: [String]] = [:]
    private(set) var droppedByDelete = 0

    func update(_ name: String, _ record: SimulatedRecord, from device: String, to other: String) {
        if deleted.contains(name) {
            droppedByDelete += 1
            queues[device, default: []].append(name)
            return
        }
        records[name] = record
        queues[other, default: []].append(name)
    }

    func delete(_ name: String, to other: String) {
        deleted.insert(name)
        records.removeValue(forKey: name)
        queues[other, default: []].append(name)
    }

    /// The names queued for `device`, each once, in the order they were first queued, minus those `holding` keeps,
    /// which stay queued.
    func take(for device: String, holding: SimulatedHold) -> [String] {
        var seen: Set<String> = []
        var taken: [String] = []
        var kept: [String] = []
        for name in queues[device] ?? [] where seen.insert(name).inserted {
            if holding.keeps(name) { kept.append(name) } else { taken.append(name) }
        }
        queues[device] = kept
        return taken
    }

    /// The current state of a name: its record, or `nil` once it is deleted.
    func state(of name: String) -> SimulatedRecord? { deleted.contains(name) ? nil : records[name] }
}

// MARK: A device

/// One run of the repair on a device, with what pass 6 deleted, by record name.
struct SimulatedRun {
    var device: String
    var at: Date
    var deleted: [String]
    var report: RepairReport
    /// `DedupeInvariants` on the device's own read before the run, its deletes and its read after: each device's own
    /// deletes are valid on its own view.
    var ownViolations: [DedupeInvariantViolation]
    /// `RepairInvariants` on a run whose passes 1 to 5 wrote (empty otherwise).
    var repairViolations: [RepairInvariantViolation] = []
}

/// One device: a store on disk (`DedupeStoreFixture`), its own sightings (a defaults suite and the store identifier
/// `device-<label>`, read back at every run), its own start of the last successful import and `hasCompletedImport`
/// (false until its first simulated import, as in the app), and its record-name map.
final class SimulatedDevice {
    let label: String
    let fixture: DedupeStoreFixture
    private let defaults: TestDefaultsSuite
    /// The mode of pass 6 on this device: `.importGate` with the switch on, or `.noGate`.
    var mode: TrashPurgeMode
    var settle = DedupeGate.standardSettle
    private(set) var lastImportStart: Date?
    private(set) var hasCompletedImport = false

    private(set) var nameOf: [PersistentIdentifier: String] = [:]
    private var idOf: [String: PersistentIdentifier] = [:]
    private var documents = 0
    /// The last version of each record the device exported or received, as applied here.
    var baseline: [String: SimulatedRecord] = [:]
    /// The device's records and document snapshots after its last step.
    var known: [String: SimulatedRecord] = [:]
    var knownSnapshots: [String: DedupeSnapshot<String>] = [:]
    /// The device's own view (pass 6's read, no pending link counted) after its last step.
    var knownView: [String: DedupeSnapshot<String>] = [:]
    /// Links to records not yet received: row name → field → target names.
    var pending: [String: [String: Set<String>]] = [:]
    /// Links to records deleted at the cloud, as received: they read `nil` here, but the record keeps them, so a device
    /// never sends back what it received (row name → field → target names).
    var dangling: [String: [String: Set<String>]] = [:]
    /// Names this device held and no longer holds, or received a delete for: a link to one of them is never pending.
    private(set) var gone: Set<String> = []
    /// Whether an import fills in a pending link when its record arrives (H3's counter-proof turns it off).
    var resolvesPendingLinks = true

    init(_ label: String, mode: TrashPurgeMode) throws {
        self.label = label
        self.mode = mode
        fixture = try DedupeStoreFixture()
        defaults = TestDefaultsSuite(topic: "DedupeTwoDevice")
    }

    func remove() {
        fixture.remove()
        defaults.remove()
    }

    var other: String { label == "A" ? "B" : "A" }

    /// The device's sightings, read back from its defaults suite.
    var sightings: DedupeSightings { DedupeSightings(defaultsSuite: defaults.name, storeIdentifier: "device-\(label)") }

    var gate: DedupeGate {
        mode == .noGate
            ? DedupeGate(mode: .noGate)
            : DedupeGate(mode: mode, lastImportStart: lastImportStart, settle: settle, cloudKitAllowed: true)
    }

    func name(of id: PersistentIdentifier) -> String? { nameOf[id] }
    func id(of name: String) -> PersistentIdentifier? { idOf[name] }

    private func assign(_ name: String, to id: PersistentIdentifier) throws {
        // A name whose row is gone may arrive again (a record the cloud delivers after its delete).
        guard idOf[name] == nil || gone.contains(name) else {
            throw SimulationError("\(label): the name \(name) is taken")
        }
        if let old = idOf[name] { nameOf[old] = nil }
        gone.remove(name)
        nameOf[id] = name
        idOf[name] = id
    }

    struct Rows {
        var documents: [Document]
        var files: [DocumentFile]
        var thumbnails: [DocumentThumbnail]
        var texts: [DocumentText]
        var tags: [DokumentumCore.Tag]
        var correspondents: [Correspondent]
        var types: [DocumentType]

        init(_ context: ModelContext) throws {
            documents = try context.fetch(FetchDescriptor<Document>())
            files = try context.fetch(FetchDescriptor<DocumentFile>())
            thumbnails = try context.fetch(FetchDescriptor<DocumentThumbnail>())
            texts = try context.fetch(FetchDescriptor<DocumentText>())
            tags = try context.fetch(FetchDescriptor<DokumentumCore.Tag>())
            correspondents = try context.fetch(FetchDescriptor<Correspondent>())
            types = try context.fetch(FetchDescriptor<DocumentType>())
        }

        var all: [any PersistentModel] {
            var all: [any PersistentModel] = documents
            all += files as [any PersistentModel]
            all += thumbnails as [any PersistentModel]
            all += texts as [any PersistentModel]
            all += tags as [any PersistentModel]
            all += correspondents as [any PersistentModel]
            all += types as [any PersistentModel]
            return all
        }
    }

    /// Names every row not named yet. Metadata first (by kind and `instanceID`), then documents in the order of their
    /// `instanceID` and token (seeded before this is called), then each blob after its document.
    private func nameNewRows(_ rows: Rows) throws {
        for tag in rows.tags where nameOf[tag.persistentModelID] == nil {
            try assign("\(label)-tag:\(tag.instanceID.uuidString)", to: tag.persistentModelID)
        }
        for record in rows.correspondents where nameOf[record.persistentModelID] == nil {
            try assign("\(label)-correspondent:\(record.instanceID.uuidString)", to: record.persistentModelID)
        }
        for record in rows.types where nameOf[record.persistentModelID] == nil {
            try assign("\(label)-type:\(record.instanceID.uuidString)", to: record.persistentModelID)
        }
        let unnamed = rows.documents.filter { nameOf[$0.persistentModelID] == nil }.sorted {
            ($0.instanceID.uuidString, $0.tiebreaker?.uuidString ?? "")
                < ($1.instanceID.uuidString, $1.tiebreaker?.uuidString ?? "")
        }
        for document in unnamed {
            documents += 1
            try assign("\(label)-\(documents)", to: document.persistentModelID)
        }
        func blob(_ row: any PersistentModel, _ document: Document?, _ kind: String) throws {
            guard nameOf[row.persistentModelID] == nil else { return }
            guard let document, let owner = nameOf[document.persistentModelID] else {
                throw SimulationError("\(label): a new \(kind) without a document")
            }
            try assign("\(owner).\(kind)", to: row.persistentModelID)
        }
        for file in rows.files { try blob(file, file.document, "file") }
        for thumbnail in rows.thumbnails { try blob(thumbnail, thumbnail.document, "thumbnail") }
        for text in rows.texts { try blob(text, text.document, "text") }
    }

    /// Every record of the store by name, after naming the new rows. A link still pending reads as its target, so a
    /// link the device could not resolve yet is never sent as `nil`.
    func scan() throws -> [String: SimulatedRecord] {
        let rows = try Rows(ModelContext(fixture.container))
        try nameNewRows(rows)
        // A row deleted here (a dedupe delete, a user's delete, a cascade) waits for no link any more, and a record
        // deleted here is never awaited: a link to it stays `nil` for good.
        let present = Set(rows.all.compactMap { nameOf[$0.persistentModelID] })
        for name in pending.keys where !present.contains(name) { pending[name] = nil }
        for name in dangling.keys where !present.contains(name) { dangling[name] = nil }
        gone.formUnion(Set(idOf.keys).subtracting(present))
        let name: SimulatedCodec.Name = { self.nameOf[$0] }
        var records: [String: SimulatedRecord] = [:]
        func add(_ row: any PersistentModel, _ record: SimulatedRecord) throws {
            guard let rowName = nameOf[row.persistentModelID] else { throw SimulationError("unnamed row") }
            var record = record
            let awaited = (pending[rowName] ?? [:]).merging(dangling[rowName] ?? [:]) { $0.union($1) }
            for (field, targets) in awaited {
                switch record.fields[field] {
                case .links(let held)?: record.fields[field] = .links(held.union(targets))
                case .link(nil)?: record.fields[field] = .link(targets.first)
                default: break
                }
            }
            records[rowName] = record
        }
        for row in rows.documents { try add(row, SimulatedCodec.record(of: row, name: name)) }
        for row in rows.files { try add(row, SimulatedCodec.record(of: row)) }
        for row in rows.thumbnails { try add(row, SimulatedCodec.record(of: row)) }
        for row in rows.texts { try add(row, SimulatedCodec.record(of: row)) }
        for row in rows.tags { try add(row, SimulatedCodec.record(of: row, name: name)) }
        for row in rows.correspondents { try add(row, SimulatedCodec.record(of: row)) }
        for row in rows.types { try add(row, SimulatedCodec.record(of: row)) }
        return records
    }

    /// The `instanceID` a metadata record name holds (`A-tag:<instanceID>`).
    static func metadataInstance(_ name: String) -> UUID? {
        name.split(separator: ":").last.flatMap { UUID(uuidString: String($0)) }
    }

    /// Every document row as pass 6 reads it (`DedupeStore.snapshot(of:)`), keyed by record name. With
    /// `withPendingLinks`, a link not yet received counts as held: the row as its writer made it (the full view).
    func snapshots(withPendingLinks: Bool = true) throws -> [String: DedupeSnapshot<String>] {
        var snapshots: [String: DedupeSnapshot<String>] = [:]
        for row in try DedupeStore.rows(in: fixture.container) {
            guard let name = nameOf[row.key.id] else { throw SimulationError("\(label): an unnamed document") }
            var snapshot = Self.rekeyed(row.snapshot, name)
            if withPendingLinks {
                for (field, targets) in pending[name] ?? [:] {
                    switch field {
                    case "file": snapshot.linkedBlobs.insert(.file)
                    case "thumbnail": snapshot.linkedBlobs.insert(.thumbnail)
                    case "text": snapshot.linkedBlobs.insert(.text)
                    case "tags": snapshot.tags.formUnion(targets.compactMap(Self.metadataInstance))
                    case "correspondent": snapshot.correspondent = targets.first.flatMap(Self.metadataInstance)
                    case "documentType": snapshot.documentType = targets.first.flatMap(Self.metadataInstance)
                    default: break
                    }
                }
            }
            snapshots[name] = snapshot
        }
        return snapshots
    }

    static func rekeyed<Key>(_ row: DedupeSnapshot<Key>, _ key: String) -> DedupeSnapshot<String> {
        DedupeSnapshot(
            key: key, id: row.id, instanceID: row.instanceID, tiebreaker: row.tiebreaker, contentHash: row.contentHash,
            originalFileName: row.originalFileName, sourceRaw: row.sourceRaw, createdAt: row.createdAt,
            modifiedAt: row.modifiedAt, deletedAt: row.deletedAt, processingStateRaw: row.processingStateRaw,
            title: row.title, documentDate: row.documentDate, isInbox: row.isInbox, correspondent: row.correspondent,
            documentType: row.documentType, notes: row.notes, isFavorite: row.isFavorite, deadlineDay: row.deadlineDay,
            deadlineLabel: row.deadlineLabel, deadlineSetAt: row.deadlineSetAt, deadlineDoneAt: row.deadlineDoneAt,
            deadlineDismissedDay: row.deadlineDismissedDay, archiveSerialNumber: row.archiveSerialNumber,
            textSourceRaw: row.textSourceRaw, pageCount: row.pageCount, fileSize: row.fileSize,
            linkedBlobs: row.linkedBlobs, tags: row.tags, hasDanglingReference: row.hasDanglingReference)
    }

    /// What an import found that a case must state (0 unless it says otherwise).
    struct Counters: Equatable {
        /// An update over a local change not yet exported, applied.
        var overwrittenLocalChange = 0
        /// An update for a record the device deleted and has not exported, not applied.
        var updateForLocalDelete = 0
    }
    private(set) var counters = Counters()

    /// Applies what an import delivers, in order, in one save: a delete removes the row by name (an unknown name is a
    /// no-op; the store's cascade takes a document's blobs), an update inserts the row or overwrites every field. A link
    /// to a name the device does not hold reads `nil` and stays pending until that record arrives.
    func apply(_ deliveries: [(name: String, record: SimulatedRecord?)], startedAt: Date) throws {
        let current = try scan()
        let context = ModelContext(fixture.container)
        var rows: [String: any PersistentModel] = [:]
        for row in try Rows(context).all {
            if let name = nameOf[row.persistentModelID] { rows[name] = row }
        }
        var inserted: [(String, any PersistentModel)] = []
        var updated: Set<String> = []
        let earlier = Set(pending.keys)
        for (name, record) in deliveries {
            guard let record else {
                if let row = rows[name] {
                    context.delete(row)
                    rows[name] = nil
                }
                pending[name] = nil
                dangling[name] = nil
                baseline[name] = nil
                gone.insert(name)
                // Every link to the deleted record, awaited or held, now dangles.
                let linking = current.merging(updated.compactMap { row in baseline[row].map { (row, $0) } }) { $1 }
                for (row, record) in linking where row != name && rows[row] != nil {
                    for (field, targets) in record.links where targets.contains(name) {
                        dangling[row, default: [:]][field, default: []].insert(name)
                        pending[row]?[field]?.remove(name)
                        if pending[row]?[field]?.isEmpty == true { pending[row]?[field] = nil }
                        if pending[row]?.isEmpty == true { pending[row] = nil }
                    }
                }
                continue
            }
            if baseline[name] != nil, current[name] == nil {
                // Deleted here and not exported yet: the local delete stays queued and wins at the cloud.
                counters.updateForLocalDelete += 1
                continue
            }
            let row: any PersistentModel
            if let existing = rows[name] {
                if current[name] != baseline[name] { counters.overwrittenLocalChange += 1 }
                try SimulatedCodec.write(record, into: existing)
                row = existing
            } else {
                row = try SimulatedCodec.insert(record, into: context)
                rows[name] = row
                inserted.append((name, row))
            }
            baseline[name] = record
            updated.insert(name)
            pending[name] = nil
            dangling[name] = nil
            for (field, targets) in record.links {
                let held = targets.sorted().compactMap { rows[$0] }
                try SimulatedCodec.link(field, of: row, to: held)
                let missing = targets.filter { rows[$0] == nil && !gone.contains($0) }
                if !missing.isEmpty { pending[name, default: [:]][field] = missing }
                let deleted = targets.filter { rows[$0] == nil && gone.contains($0) }
                if !deleted.isEmpty { dangling[name, default: [:]][field] = deleted }
            }
        }
        // Links whose record arrived in this import, or since: filled in, and the baseline with them.
        for (name, fields) in pending {
            guard let row = rows[name] else { continue }
            if !resolvesPendingLinks, earlier.contains(name) { continue }
            for (field, targets) in fields {
                let arrived = targets.filter { rows[$0] != nil }
                guard !arrived.isEmpty else { continue }
                try SimulatedCodec.add(field, of: row, arrived.sorted().compactMap { rows[$0] })
                let left = targets.subtracting(arrived)
                pending[name]?[field] = left.isEmpty ? nil : left
            }
            if pending[name]?.isEmpty == true { pending[name] = nil }
        }
        try context.save()
        for (name, row) in inserted { try assign(name, to: row.persistentModelID) }
        lastImportStart = startedAt
        hasCompletedImport = true
    }
}

// MARK: The world

/// One delete of pass 6 on a device, by record name.
struct SimulatedDelete: Equatable {
    var name: String
    var device: String
    var at: Date
    /// The device's `lastImportStart` for the run.
    var importStart: Date?
    /// The last step before the run that changed the device's view of the row's group.
    var lastChange: Date?
    /// The keeper the device named, on its own view.
    var ownKeeper: String
}

/// One step of a case's schedule: a time (days after `dedupeTime`) and what happens then. `play` runs the steps in the
/// order of their times, steps of one time in the order given.
struct SimulatedStep {
    var day: Double
    var label: String
    var action: (TwoDeviceWorld, Date) async throws -> Void

    init(_ day: Double, _ label: String, _ action: @escaping (TwoDeviceWorld, Date) async throws -> Void) {
        self.day = day
        self.label = label
        self.action = action
    }
}

/// Two devices, the cloud between them, the full view and the union of both devices' deletes. Each case builds one,
/// plays its schedule and calls `remove()` in a `defer`.
final class TwoDeviceWorld {
    let cloud = SimulatedCloud()
    let a: SimulatedDevice
    let b: SimulatedDevice
    let seed: UInt64
    private var generator: SeededGenerator
    private var tokens: [Int]
    /// Whether the harness overwrites the importer's random tokens with seeded ones (S1's first counter-proof turns it
    /// off).
    var seedsTokens = true

    /// The truth at write time: every document any device wrote, in the last version written.
    private(set) var full: [String: DedupeSnapshot<String>] = [:]
    /// Both devices' deletes, in order.
    private(set) var deletes: [SimulatedDelete] = []
    private(set) var runs: [SimulatedRun] = []
    /// Rows written by passes 1 to 5 (expected 0 in every case).
    private(set) var repairWrites = 0
    /// Names by the labels of the case's specs (`K`, `L`, …).
    private(set) var names: [String: String] = [:]
    /// With `checksEveryStep`, the oracle runs after every step and its first violation is recorded.
    var checksEveryStep = true
    private(set) var log: [String] = []
    /// Per device and group, the time of the last step that changed the device's view of the group (S1b).
    private(set) var lastChange: [String: [UUID: Date]] = ["A": [:], "B": [:]]
    /// The day of the step being played.
    private(set) var lastDay: Double?
    /// Called after every step.
    var afterStep: ((TwoDeviceWorld, String) throws -> Void)?

    init(seed: UInt64 = 0, mode: TrashPurgeMode = .importGate) throws {
        self.seed = seed
        generator = SeededGenerator(seed: seed)
        tokens = Array(1...9_999)
        tokens.shuffle(using: &generator)
        a = try SimulatedDevice("A", mode: mode)
        b = try SimulatedDevice("B", mode: mode)
    }

    func remove() {
        a.remove()
        b.remove()
    }

    func device(_ label: String) -> SimulatedDevice { label == "A" ? a : b }

    /// `dedupeTime` plus `days`, in whole milliseconds. Called with `Double` literals (`day(7.0)`): the test target's
    /// global `at(_ seconds: Int)` would take an integer literal as seconds since 1970.
    func day(_ days: Double) -> Date {
        dedupeTime.addingTimeInterval((days * 86_400_000).rounded() / 1_000)
    }

    func days(_ date: Date) -> Double { (date.timeIntervalSince(dedupeTime) / 86_400 * 1_000).rounded() / 1_000 }

    func randomInt(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &generator) }
    func randomBool() -> Bool { Bool.random(using: &generator) }
    func shuffled<T>(_ items: [T]) -> [T] { items.shuffled(using: &generator) }

    /// The record name of a spec's label.
    func name(_ label: String) -> String { names[label] ?? "?\(label)" }

    /// A prefix for every failure message: the seed, the tokens and the record names.
    var trace: String {
        let documents = full.values.sorted { $0.key < $1.key }.map {
            "\($0.key)(i\($0.instanceID.uuidString.suffix(2)) t\($0.tiebreaker?.uuidString.suffix(4) ?? "nil"))"
        }
        return "seed \(seed); rows \(documents.joined(separator: " ")); deletes "
            + deletes.map { "\($0.name)@\($0.device)\(days($0.at))" }.joined(separator: " ")
    }

    // MARK: Local writes

    /// Records a local write on `device`: names the new rows and writes every changed document into the full view.
    func noteWrite(on device: SimulatedDevice, at date: Date) throws {
        let records = try device.scan()
        let snapshots = try device.snapshots()
        for (name, snapshot) in snapshots where device.knownSnapshots[name] != snapshot { full[name] = snapshot }
        for name in device.knownSnapshots.keys where snapshots[name] == nil { full[name] = nil }
        device.known = records
        try noteView(of: device, at: date)
        device.knownSnapshots = snapshots
    }

    /// Records the groups whose rows changed in the device's own view (pass 6's read: a link not yet received counts
    /// as missing, so a blob or tag that arrives later is a change, as it is for the settle).
    private func noteView(of device: SimulatedDevice, at date: Date) throws {
        func groups(_ rows: [String: DedupeSnapshot<String>]) -> [UUID: Set<DedupeSnapshot<String>>] {
            Dictionary(grouping: rows.values, by: \.id).mapValues(Set.init)
        }
        let view = try device.snapshots(withPendingLinks: false)
        let before = groups(device.knownView)
        let after = groups(view)
        for id in Set(before.keys).union(after.keys) where before[id] != after[id] {
            lastChange[device.label]?[id] = date
        }
        device.knownView = view
    }

    /// Writes the rows of `specs` (one group) on `device` (a harness insert) and names them by their labels.
    func insert(_ specs: [DedupeSpec], id: UUID, on device: SimulatedDevice, at date: Date) throws {
        let keys = try device.fixture.insert(specs, id: id)
        try noteWrite(on: device, at: date)
        for (label, key) in keys { names[label] = device.name(of: key) }
    }

    /// Changes the row `name` on `device` in a fresh context and saves (a user's edit).
    func edit(
        _ name: String, on device: SimulatedDevice, at date: Date, _ change: (Document, ModelContext) throws -> Void
    )
        throws
    {
        let id = try #require(device.id(of: name), "\(device.label) does not hold \(name)")
        try device.fixture.edit(id, change)
        try noteWrite(on: device, at: date)
    }

    /// A user's write of any kind on `device` in a fresh context.
    func write(on device: SimulatedDevice, at date: Date, _ change: (ModelContext) throws -> Void) throws {
        let context = ModelContext(device.fixture.container)
        try change(context)
        try context.save()
        try noteWrite(on: device, at: date)
    }

    /// The row `name` of `device` in `context`.
    func row<T: PersistentModel>(_ name: String, of device: SimulatedDevice, in context: ModelContext) throws -> T {
        let id = try #require(device.id(of: name), "\(device.label) does not hold \(name)")
        return try #require(context.model(for: id) as? T, "\(name) is not a \(T.self)")
    }

    /// Imports an archive folder into `device` with `ArchiveImporter`, then overwrites every new row's token with a
    /// seeded one (in a fresh context, before naming), so a seed fixes which copy is minimal.
    func importArchive(_ folder: URL, into device: SimulatedDevice, at date: Date) async throws {
        let result = try await ArchiveImportFixtures.importing(folder, into: device.fixture.container)
        #expect(result.report.imported > 0, "\(device.label): the archive import inserted nothing")
        if seedsTokens {
            let context = ModelContext(device.fixture.container)
            let rows = try SimulatedDevice.Rows(context)
            let new = rows.documents.filter { device.name(of: $0.persistentModelID) == nil }
                .sorted { ($0.instanceID.uuidString, $0.title) < ($1.instanceID.uuidString, $1.title) }
            for document in new { document.tiebreaker = copyToken(tokens.removeLast()) }
            for tag in rows.tags where device.name(of: tag.persistentModelID) == nil {
                tag.tiebreaker = copyToken(tokens.removeLast())
            }
            for record in rows.correspondents where device.name(of: record.persistentModelID) == nil {
                record.tiebreaker = copyToken(tokens.removeLast())
            }
            for record in rows.types where device.name(of: record.persistentModelID) == nil {
                record.tiebreaker = copyToken(tokens.removeLast())
            }
            try context.save()
        }
        try noteWrite(on: device, at: date)
    }

    // MARK: Runs, exports, imports

    /// Runs the repair with pass 6 on `device` at `date`, again while a run saves (the scheduler's rule; more than four
    /// runs fail the case).
    @discardableResult
    func run(_ device: SimulatedDevice, at date: Date) throws -> [String] {
        _ = try device.scan()
        var deleted: [String] = []
        for attempt in 1... {
            guard attempt <= 4 else {
                Issue.record("\(device.label) at day \(days(date)): a fifth run. \(trace)")
                break
            }
            let before = try device.snapshots(withPendingLinks: false)
            let repairBefore = try RepairSnapshotReader.keyed(of: ModelContext(device.fixture.container))
            let report = try device.fixture.run(
                device.gate, now: date, sightings: device.sightings, hasCompletedImport: device.hasCompletedImport)
            let names = try report.dedupe.applied.map {
                try #require(device.name(of: $0.loser.id), "an unnamed loser")
            }
            let keepers = try report.dedupe.applied.map {
                try #require(device.name(of: $0.keeper.id), "an unnamed keeper")
            }
            let after = try device.snapshots(withPendingLinks: false)
            // A run whose passes 1 to 5 wrote did not run pass 6; its own view changed outside pass 6.
            let own =
                !report.plan.operations.isEmpty
                ? []
                : DedupeInvariants.violations(
                    before: Array(before.values),
                    plan: DedupePlan(zip(names, keepers).map { .delete(loser: $0, keeper: $1) }),
                    after: Array(after.values))
            // A run whose passes 1 to 5 wrote is checked as `CheckedRepair` checks a run (pass 6 did not run in it).
            let repair =
                report.plan.operations.isEmpty
                ? []
                : RepairInvariants.violations(
                    before: repairBefore.excluding([]), plan: report.plan,
                    after: try RepairSnapshotReader.full(of: ModelContext(device.fixture.container)),
                    relinkable: report.relinkable)
            runs.append(
                SimulatedRun(
                    device: device.label, at: date, deleted: names, report: report, ownViolations: own,
                    repairViolations: repair))
            for (name, keeper) in zip(names, keepers) {
                // Every row the dedupe deletes was written into the full view, or the oracle could not judge it.
                #expect(full[name] != nil, "\(device.label) deleted \(name), which is not in the full view. \(trace)")
                let change = full[name].flatMap { lastChange[device.label]?[$0.id] }
                deletes.append(
                    SimulatedDelete(
                        name: name, device: device.label, at: date, importStart: device.lastImportStart,
                        lastChange: change, ownKeeper: keeper))
            }
            deleted += names
            log.append("\(device.label) \(days(date)) run: deleted \(names), saves \(report.saves)")
            if !report.plan.operations.isEmpty { repairWrites += report.plan.operations.count }
            if report.saves == 0 { break }
        }
        // Deletes stay in the full view; anything else a run changed is a repair write.
        let records = try device.scan()
        let snapshots = try device.snapshots()
        for (name, snapshot) in snapshots where device.knownSnapshots[name] != snapshot { full[name] = snapshot }
        device.known = records
        try noteView(of: device, at: date)
        device.knownSnapshots = snapshots
        return deleted
    }

    /// Sends what changed on `device` since the last version of each record it exported or received: an update for
    /// each record whose record differs from that version, a delete for each name whose row is gone. `holding` keeps
    /// records back. Returns the number of names sent.
    @discardableResult
    func export(from device: SimulatedDevice, at date: Date, holding: SimulatedHold = .nothing) throws -> Int {
        let current = try device.scan()
        var sent: [String] = []
        for name in current.keys.sorted() where current[name] != device.baseline[name] && !holding.keeps(name) {
            guard let record = current[name] else { continue }
            cloud.update(name, record, from: device.label, to: device.other)
            device.baseline[name] = record
            sent.append(name)
        }
        for name in device.baseline.keys.sorted() where current[name] == nil && !holding.keeps(name) {
            cloud.delete(name, to: device.other)
            device.baseline[name] = nil
            sent.append("-" + name)
        }
        if !sent.isEmpty { log.append("\(device.label) \(days(date)) export: \(sent)") }
        return sent.count
    }

    /// An import on `device` that starts at `date`: the names queued for it, each once in its current cloud state,
    /// except those `holding` keeps; with `shuffled`, in a seeded order. Then `lastImportStart = date` and
    /// `hasCompletedImport = true`. Returns the number of names delivered.
    @discardableResult
    func receive(
        on device: SimulatedDevice, at date: Date, holding: SimulatedHold = .nothing, shuffled: Bool = false
    ) throws -> Int {
        var names = cloud.take(for: device.label, holding: holding)
        if shuffled { names = self.shuffled(names) }
        try device.apply(names.map { ($0, cloud.state(of: $0)) }, startedAt: date)
        if !names.isEmpty { log.append("\(device.label) \(days(date)) import: \(names)") }
        device.known = try device.scan()
        let snapshots = try device.snapshots()
        try noteView(of: device, at: date)
        device.knownSnapshots = snapshots
        return names.count
    }

    // MARK: Schedules

    /// Plays `steps` in the order of their days (steps of one day in the order given), checking after each.
    func play(_ steps: [SimulatedStep]) async throws {
        let ordered = steps.enumerated().sorted { ($0.element.day, $0.offset) < ($1.element.day, $1.offset) }
        for (_, step) in ordered {
            lastDay = step.day
            try await step.action(self, day(step.day))
            try check("\(step.label) at day \(step.day)")
        }
    }

    /// The oracle after a step, and `afterStep`.
    func check(_ label: String) throws {
        if checksEveryStep {
            let found = violations()
            if !found.isEmpty {
                Issue.record("after \(label): \(found). \(trace)")
                checksEveryStep = false
            }
        }
        try afterStep?(self, label)
    }

    /// An import on `device` at `day`, its runs and an export of everything `exportHolding` does not keep (`nil`: no
    /// export).
    static func sync(
        _ device: String, at day: Double, holding: SimulatedHold = .nothing, runs: Bool = true,
        exportHolding: SimulatedHold? = .nothing
    ) -> SimulatedStep {
        SimulatedStep(day, "\(device) sync") { world, date in
            let device = world.device(device)
            try world.receive(on: device, at: date, holding: holding)
            if runs { try world.run(device, at: date) }
            if let exportHolding { try world.export(from: device, at: date, holding: exportHolding) }
        }
    }

    /// `sync` on every day of `days`.
    static func daily(
        _ device: String, _ days: ClosedRange<Int>, holding: SimulatedHold = .nothing, runs: Bool = true,
        exportHolding: SimulatedHold? = .nothing
    ) -> [SimulatedStep] {
        days.map { sync(device, at: Double($0), holding: holding, runs: runs, exportHolding: exportHolding) }
    }

    static func runOnly(_ device: String, at day: Double) -> SimulatedStep {
        SimulatedStep(day, "\(device) run") { world, date in try world.run(world.device(device), at: date) }
    }

    static func exportOnly(_ device: String, at day: Double, holding: SimulatedHold = .nothing) -> SimulatedStep {
        SimulatedStep(day, "\(device) export") { world, date in
            try world.export(from: world.device(device), at: date, holding: holding)
        }
    }

    static func importOnly(_ device: String, at day: Double, holding: SimulatedHold = .nothing) -> SimulatedStep {
        SimulatedStep(day, "\(device) import") { world, date in
            try world.receive(on: world.device(device), at: date, holding: holding)
        }
    }

    // MARK: The oracle

    /// The union of both devices' deletes, each named against the first minimal row before it in the full view.
    var union: DedupePlan<String> {
        var seen: Set<String> = []
        return DedupePlan(
            deletes.compactMap { delete in
                guard seen.insert(delete.name).inserted else { return nil }
                return .delete(loser: delete.name, keeper: keeper(of: delete.name))
            })
    }

    private static func order(_ a: DedupeSnapshot<String>, _ b: DedupeSnapshot<String>) -> Bool {
        (a.instanceID.uuidString, a.tiebreaker?.uuidString ?? "~", a.key)
            < (b.instanceID.uuidString, b.tiebreaker?.uuidString ?? "~", b.key)
    }

    /// The first minimal row of the full view that precedes `name`, or the group's first minimal row if none does (the
    /// oracle then reports it).
    func keeper(of name: String) -> String {
        guard let row = full[name] else { return name }
        let group = full.values.filter { $0.id == row.id }
        let minimal = group.filter { candidate in
            !group.contains { CopyOrder.precedes($0.orderCopy, candidate.orderCopy) }
        }
        .sorted(by: Self.order)
        return minimal.first { CopyOrder.precedes($0.orderCopy, row.orderCopy) }?.key ?? minimal.first?.key ?? name
    }

    /// The minimal rows of a group in the full view (no row of the group precedes them).
    func minimalRows(of id: UUID) -> [String] {
        let group = full.values.filter { $0.id == id }
        return group.filter { candidate in
            !group.contains { CopyOrder.precedes($0.orderCopy, candidate.orderCopy) }
        }
        .sorted(by: Self.order).map(\.key)
    }

    /// `DedupeInvariants` on the full view, the union of both devices' deletes and `after` (by default the full view
    /// without the deleted rows).
    func violations(after: [DedupeSnapshot<String>]? = nil) -> [DedupeInvariantViolation] {
        let deleted = Set(deletes.map(\.name))
        let before = Array(full.values)
        return DedupeInvariants.violations(
            before: before, plan: union, after: after ?? before.filter { !deleted.contains($0.key) })
    }

    /// The oracle's violations by invariant, as `[D4: 8]`.
    func violationCounts(after: [DedupeSnapshot<String>]? = nil) -> [String: Int] {
        Dictionary(grouping: violations(after: after), by: { $0.invariant.rawValue.uppercased() }).mapValues(\.count)
    }

    /// The days on which `device` deleted, by record name.
    func deleteDays(_ device: String) -> [String: Double] {
        Dictionary(
            deletes.filter { $0.device == device }.map { ($0.name, days($0.at)) },
            uniquingKeysWith: { first, _ in first })
    }

    // MARK: The end check

    /// Whether two rows of one `instanceID` on `device` hold other tags, another correspondent or another type.
    static func copiesDifferInReferences(_ device: SimulatedDevice) throws -> Bool {
        let rows = try device.snapshots(withPendingLinks: false).values
        return Dictionary(grouping: rows, by: \.instanceID).values.contains { copies in
            Set(
                copies.map {
                    "\($0.tags.sorted()) \(String(describing: $0.correspondent)) \(String(describing: $0.documentType))"
                }
            )
            .count > 1
        }
    }

    /// What a case expects of the counters.
    struct Expected {
        var droppedByDelete = 0
        var updateForLocalDelete = 0
        var overwrittenLocalChange = 0
        /// Whether the oracle on each device's final rows must be empty (a pinned case checks its count itself).
        var oracleOnFinalRows = true
        /// Whether the counters are checked (S8's mirror loses edits by design and states none).
        var checksCounters = true
        /// The writes of passes 1 to 5 the case allows (`nil`: any; S1 and S1b deliver blobs before their documents,
        /// and pass 4 may then link one).
        var repairWrites: Int? = 0
        /// Whether no write of passes 1 to 5 may break `RepairInvariants` (S1 pins its I5 itself and passes `false`).
        var noRepairViolations = true
        /// Documents left without a file on each device by the schedule itself (a copy whose file never arrives; 0 in
        /// every case but `b1d…`).
        var documentsWithoutFile = 0
        /// Unlinked files left on each device by the schedule itself (a stray file of a deleted row; 0 in every case but
        /// `b1c…` and `b1d…`).
        var strayFiles = 0
    }

    /// The end check of every case (plan 2.3): (a) the oracle on each device's final rows, (b) both stores hold the same
    /// records by name, (c) `CheckedRepair` with no gate deletes and saves nothing, (d) one file and one text per
    /// document, a thumbnail per document that links one, no orphan, (e) the counters.
    func endCheck(_ expected: Expected = Expected(), sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let recordsA = try a.scan()
        let recordsB = try b.scan()
        let rowsA = try a.snapshots(withPendingLinks: false)
        let rowsB = try b.snapshots(withPendingLinks: false)
        if expected.oracleOnFinalRows {
            for (label, rows) in [("A", rowsA), ("B", rowsB)] {
                let found = violations(after: Array(rows.values))
                #expect(found.isEmpty, "(a) on \(label): \(found). \(trace)", sourceLocation: sourceLocation)
            }
        }
        let onlyA = Set(recordsA.keys).subtracting(recordsB.keys).sorted()
        let onlyB = Set(recordsB.keys).subtracting(recordsA.keys).sorted()
        #expect(
            onlyA.isEmpty && onlyB.isEmpty, "(b) names: only A \(onlyA), only B \(onlyB). \(trace)",
            sourceLocation: sourceLocation)
        let differing = recordsA.keys.filter { recordsB[$0] != nil && recordsA[$0] != recordsB[$0] }.sorted()
        #expect(differing.isEmpty, "(b) records differ: \(differing). \(trace)", sourceLocation: sourceLocation)
        #expect(rowsA == rowsB, "(b) snapshots differ. \(trace)", sourceLocation: sourceLocation)
        for device in [a, b] {
            #expect(
                device.pending.isEmpty, "\(device.label) pending: \(device.pending)", sourceLocation: sourceLocation)
            let report: RepairReport
            if try Self.copiesDifferInReferences(device) {
                // `RepairInvariants` I3 compares each row with the first row of its `instanceID` after the run, so
                // copies of one `instanceID` with other tags or references read as a dropped reference although
                // nothing changed. Such a store is checked without `CheckedRepair`: the same run, then the rows.
                let before = try device.fixture.states()
                report = try device.fixture.run(DedupeGate(mode: .noGate), now: repairTime)
                #expect(report.plan.operations.isEmpty, "(c) on \(device.label)", sourceLocation: sourceLocation)
                #expect(try device.fixture.states() == before, "(c) on \(device.label)", sourceLocation: sourceLocation)
            } else {
                report = try await CheckedRepair.run(
                    device.fixture.store, dedupe: DedupeGate(mode: .noGate), sourceLocation: sourceLocation
                ).report
            }
            #expect(
                report.dedupe.applied.isEmpty && report.saves == 0,
                "(c) on \(device.label): \(report.dedupe.applied.count) deleted, \(report.saves) saves",
                sourceLocation: sourceLocation)
            let documents = try ModelContext(device.fixture.container).fetch(FetchDescriptor<Document>())
            let linked = [
                documents.filter { $0.file != nil }.count, documents.filter { $0.thumbnail != nil }.count,
                documents.filter { $0.text != nil }.count,
            ]
            #expect(
                linked[0] == documents.count - expected.documentsWithoutFile && linked[2] == documents.count,
                "(d) on \(device.label): \(documents.count) documents, linked \(linked)", sourceLocation: sourceLocation
            )
            #expect(
                try device.fixture.blobCounts() == [linked[0] + expected.strayFiles, linked[1], linked[2]],
                "(d) on \(device.label): an orphan blob", sourceLocation: sourceLocation)
        }
        if expected.noRepairViolations {
            let found = runs.flatMap(\.repairViolations)
            #expect(
                found.isEmpty, "(e) RepairInvariants on writes of passes 1 to 5: \(found)",
                sourceLocation: sourceLocation)
        }
        guard expected.checksCounters else { return }
        #expect(
            cloud.droppedByDelete == expected.droppedByDelete, "(e) droppedByDelete", sourceLocation: sourceLocation)
        let counters = SimulatedDevice.Counters(
            overwrittenLocalChange: a.counters.overwrittenLocalChange + b.counters.overwrittenLocalChange,
            updateForLocalDelete: a.counters.updateForLocalDelete + b.counters.updateForLocalDelete)
        #expect(
            counters
                == SimulatedDevice.Counters(
                    overwrittenLocalChange: expected.overwrittenLocalChange,
                    updateForLocalDelete: expected.updateForLocalDelete), "(e) \(counters)",
            sourceLocation: sourceLocation)
        if let allowed = expected.repairWrites {
            #expect(
                repairWrites == allowed, "(e) passes 1 to 5 wrote \(repairWrites) times", sourceLocation: sourceLocation
            )
        }
        let invalid = runs.filter { !$0.ownViolations.isEmpty }
        #expect(
            invalid.isEmpty, "a device's deletes were invalid on its own view: \(invalid.map(\.ownViolations))",
            sourceLocation: sourceLocation)
    }
}
