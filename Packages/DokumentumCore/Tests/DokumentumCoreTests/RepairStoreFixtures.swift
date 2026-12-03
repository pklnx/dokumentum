import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

// The repair tests' tools: a store on disk in a temporary folder that the test removes, a seeder that writes a
// `RepairSnapshot` into a store record by record, and the full snapshot read back for `RepairInvariants`. The
// snapshot builders follow DokumentumKit's `RepairTestSupport`, so a case reads the same in both packages.

/// A readable, fixed UUID: its `uuidString` sorts by `n`.
func uuid(_ n: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012X", n))!
}

/// Seconds, so that test dates read as an order. Whole seconds survive the store's round trip exactly.
func at(_ seconds: Int) -> Date {
    Date(timeIntervalSince1970: TimeInterval(seconds))
}

let days = 24 * 60 * 60
/// The time of every repair run in these tests: after the dates they use.
let repairTime = at(1000 * days)

/// Metadata whose `id` is `instance + 1000`, unless a test wants them to share one.
func metadata(
    _ kind: MetadataKind, _ instance: Int, _ name: String, created: Int? = nil, id: Int? = nil, parent: Int? = nil,
    mergedInto: Int? = nil, mergedAt: Date? = nil
) -> MetadataSnapshot {
    MetadataSnapshot(
        kind: kind, instanceID: uuid(instance), id: uuid(id ?? instance + 1000), createdAt: at(created ?? instance),
        mergedAt: mergedAt ?? (mergedInto == nil ? nil : at(0)), name: name, parentInstanceID: parent.map(uuid),
        mergedIntoID: mergedInto.map { uuid($0 + 1000) })
}

func tag(
    _ instance: Int, _ name: String, created: Int? = nil, id: Int? = nil, parent: Int? = nil, mergedInto: Int? = nil,
    mergedAt: Date? = nil
) -> MetadataSnapshot {
    metadata(.tag, instance, name, created: created, id: id, parent: parent, mergedInto: mergedInto, mergedAt: mergedAt)
}

func correspondent(
    _ instance: Int, _ name: String, created: Int? = nil, id: Int? = nil, mergedInto: Int? = nil, mergedAt: Date? = nil
) -> MetadataSnapshot {
    metadata(.correspondent, instance, name, created: created, id: id, mergedInto: mergedInto, mergedAt: mergedAt)
}

func document(
    _ instance: Int, id: Int? = nil, created: Int? = nil, modified: Int = 0, correspondent: Int? = nil,
    type: Int? = nil, tags: [Int] = []
) -> DocumentSnapshot {
    DocumentSnapshot(
        instanceID: uuid(instance), id: uuid(id ?? instance + 1000), createdAt: at(created ?? instance),
        modifiedAt: at(modified), correspondent: correspondent.map(uuid), documentType: type.map(uuid),
        tags: Set(tags.map(uuid)))
}

func blob(_ kind: BlobKind, _ instance: Int, created: Int? = nil, documentID: Int?, linkedTo: Int? = nil)
    -> BlobSnapshot
{
    BlobSnapshot(
        kind: kind, instanceID: uuid(instance), createdAt: at(created ?? instance),
        documentID: documentID.map { uuid($0 + 1000) }, linkedDocumentInstanceID: linkedTo.map(uuid))
}

extension RepairSnapshot {
    func record(_ instance: Int) -> MetadataSnapshot? { metadata.first { $0.instanceID == uuid(instance) } }
    func document(_ instance: Int) -> DocumentSnapshot? { documents.first { $0.instanceID == uuid(instance) } }
    func blob(_ instance: Int) -> BlobSnapshot? { blobs.first { $0.instanceID == uuid(instance) } }

    /// Sorted by `instanceID`, so two reads of the same data compare equal whatever the fetch order.
    var sorted: RepairSnapshot {
        RepairSnapshot(
            documents: documents.sorted { $0.instanceID.uuidString < $1.instanceID.uuidString },
            metadata: metadata.sorted { $0.instanceID.uuidString < $1.instanceID.uuidString },
            blobs: blobs.sorted { $0.instanceID.uuidString < $1.instanceID.uuidString })
    }

    /// The convergence test's canonical dump: sorted, without `modifiedAt` and `mergedAt`, the two values that
    /// carry the time of a device's own run.
    var canonical: RepairSnapshot {
        var result = sorted
        for index in result.documents.indices { result.documents[index].modifiedAt = at(0) }
        for index in result.metadata.indices where result.metadata[index].mergedAt != nil {
            result.metadata[index].mergedAt = at(0)
        }
        return result
    }
}

/// A store on disk in a temporary folder of its own, removed by `remove()` at the end of the test (`defer`).
/// The container stays alive until the end of the run (`ContainerKeeper`); nothing writes to it after its
/// test, so the removed files are not missed.
struct TemporaryStore {
    let folder: URL
    let container: ModelContainer

    init() throws {
        folder = try TestSupport.makeTemporaryDirectory()
        container = try TestSupport.makeContainerOnDisk(at: folder.appending(path: "Repair.store"))
    }

    func remove() {
        // Only the folder `makeTemporaryDirectory()` made.
        guard folder.lastPathComponent.hasPrefix("DokumentumTests-"),
            folder.deletingLastPathComponent().standardizedFileURL
                == FileManager.default.temporaryDirectory.standardizedFileURL
        else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// The full snapshot (every blob listed), as `RepairInvariants` needs it.
    func full() throws -> RepairSnapshot {
        try RepairSnapshotReader.full(of: ModelContext(container))
    }

    /// The full snapshot with each document row's and each blob's owner's `persistentModelID`.
    func keyed() throws -> KeyedRepairSnapshot {
        try RepairSnapshotReader.keyed(of: ModelContext(container))
    }

    /// The number of tag, correspondent and document type rows, copies and tombstones included.
    func metadataRowCounts() throws -> [Int] {
        let context = ModelContext(container)
        return [
            try context.fetchCount(FetchDescriptor<DokumentumCore.Tag>()),
            try context.fetchCount(FetchDescriptor<Correspondent>()),
            try context.fetchCount(FetchDescriptor<DocumentType>()),
        ]
    }

    /// Every hidden copy of a tag, correspondent or type (a row that is not the pick of its `instanceID`, pklnx/dokumentum-legacy#331) with
    /// its row state, sorted.
    func hiddenMetadataCopies() throws -> [String] {
        let context = ModelContext(container)
        func hidden<T: MetadataCopy>(_ rows: [T], _ state: (T) -> RowState) -> [String] {
            let picks = Set(MetadataCopies.picks(rows).map { ObjectIdentifier($0) })
            return rows.filter { !picks.contains(ObjectIdentifier($0)) }.map { "\(state($0))" }
        }
        return
            (hidden(try context.fetch(FetchDescriptor<DokumentumCore.Tag>()), RowState.capture)
            + hidden(try context.fetch(FetchDescriptor<Correspondent>()), RowState.capture)
            + hidden(try context.fetch(FetchDescriptor<DocumentType>()), RowState.capture)).sorted()
    }

    /// Every document row as pass 6 reads it.
    func dedupeRows() throws -> [DedupeSnapshot<DedupeKey>] {
        try DedupeStore.rows(in: container).map(\.snapshot)
    }

    func seed(_ snapshot: RepairSnapshot, order seed: Int? = nil) throws {
        try StoreSeeder.insert(snapshot, into: container, order: seed)
    }

    /// One run through `RepairRunner`, at `now` (`repairTime` unless a test moves the clock), with `sightings`.
    func repair(
        hasCompletedImport: Bool = true, dedupe: DedupeGate = .never, now: Date = repairTime,
        sightings: DedupeSightings? = nil
    ) async throws -> RepairReport {
        try #require(
            await RepairRunner(modelContainer: container, clock: { now }, sightings: sightings).run(
                hasCompletedImport: hasCompletedImport, dedupe: dedupe))
    }
}

/// One repaired store with the checks every repair test makes: `RepairInvariants` on the store's full
/// snapshots before and after, the run's plan equal to the plan `RepairPlanner` makes for the whole state, and
/// the store ending exactly where the planner's simulation ends (`RepairPlan.apply`), `modifiedAt` and
/// `mergedAt` included.
///
/// **The dedupe (pass 6, pklnx/dokumentum-legacy#362)** is checked apart, because I1 compares `instanceID` sets and cannot see a copy's
/// delete: `DedupeInvariants` on every row before and after, the store ending where `DedupePlan.apply(to:)` ends, the
/// run's deletes equal to `DedupePlanner`'s plan when the gate lets every group go (`.noGate`) and empty otherwise, and
/// I1 and the repair's own checks on the store without the rows the dedupe deleted (and their blobs).
struct CheckedRepair {
    let before: RepairSnapshot
    let report: RepairReport
    let after: RepairSnapshot
    let dedupeBefore: [DedupeSnapshot<DedupeKey>]
    let dedupeAfter: [DedupeSnapshot<DedupeKey>]

    var plan: RepairPlan { report.plan }

    /// The plan the run is compared with is planned with the run's `relinkable` (pass 4's wait, pklnx/dokumentum-legacy#408), so a run on
    /// `.importGate` with a waiting blob compares like for like.
    static func run(
        _ store: TemporaryStore, hasCompletedImport: Bool = true, dedupe gate: DedupeGate = .never,
        now: Date = repairTime, sightings: DedupeSightings? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> CheckedRepair {
        let keyedBefore = try store.keyed()
        let dedupeBefore = try store.dedupeRows()
        let metadataRowsBefore = try store.metadataRowCounts()
        let hiddenBefore = try store.hiddenMetadataCopies()
        let report = try await store.repair(
            hasCompletedImport: hasCompletedImport, dedupe: gate, now: now, sightings: sightings)
        let after = try store.full()
        let dedupeAfter = try store.dedupeRows()
        // pklnx/dokumentum-legacy#331, test 10: no code path deletes a tag, correspondent or type row, copies included.
        let metadataRowsAfter = try store.metadataRowCounts()
        #expect(
            metadataRowsAfter == metadataRowsBefore,
            "a metadata row was deleted: \(metadataRowsBefore) → \(metadataRowsAfter)", sourceLocation: sourceLocation)
        // The repair writes the pick only: every hidden copy holds what it held.
        #expect(
            try store.hiddenMetadataCopies() == hiddenBefore, "a hidden metadata copy was written",
            sourceLocation: sourceLocation)
        let before = keyedBefore.excluding([])
        // I1 and the repair's checks without the rows the dedupe deleted: a delete of a loser with an `instanceID` of
        // its own removes that `instanceID`, which only `DedupeInvariants` may judge.
        let kept = keyedBefore.excluding(Set(report.dedupe.applied.map(\.loser.id)))
        let violations = RepairInvariants.violations(
            before: kept, plan: report.plan, after: after, relinkable: report.relinkable)
        #expect(violations.isEmpty, "\(violations)", sourceLocation: sourceLocation)
        #expect(report.skipped.isEmpty, "skipped without a concurrent edit", sourceLocation: sourceLocation)
        let context = RepairContext(
            now: now, hasCompletedImport: hasCompletedImport, relinkable: report.relinkable)
        let expected = RepairPlanner.plan(before, context: context)
        #expect(report.plan == expected, "the store's run planned otherwise", sourceLocation: sourceLocation)
        let simulated = expected.apply(to: kept, now: now).snapshot
        #expect(after.sorted == simulated.sorted, "the store ended elsewhere", sourceLocation: sourceLocation)

        let dedupe = report.dedupe
        let noneHeld = dedupe.held.values.allSatisfy { $0.isEmpty }
        #expect(noneHeld, "held without a concurrent edit: \(dedupe.held)", sourceLocation: sourceLocation)
        if dedupe.ran {
            let found = DedupeInvariants.violations(before: dedupeBefore, plan: dedupe.plan, after: dedupeAfter)
            #expect(found.isEmpty, "\(found)", sourceLocation: sourceLocation)
            let planned = DedupePlanner.plan(dedupeBefore).plan
            let expectedDeletes = gate.effectiveMode == .noGate ? planned.operations : []
            #expect(
                dedupe.applied == expectedDeletes, "the store's dedupe deleted otherwise",
                sourceLocation: sourceLocation)
            let application = dedupe.plan.apply(to: dedupeBefore)
            #expect(application.skipped.isEmpty, "\(application.skipped)", sourceLocation: sourceLocation)
            #expect(
                Set(dedupeAfter) == Set(application.rows), "the dedupe ended elsewhere",
                sourceLocation: sourceLocation)
        } else {
            #expect(dedupe.applied.isEmpty, sourceLocation: sourceLocation)
        }
        return CheckedRepair(
            before: before, report: report, after: after, dedupeBefore: dedupeBefore, dedupeAfter: dedupeAfter)
    }
}

/// Writes a snapshot into a store as records with exactly its values (`id`, `instanceID`, dates, names,
/// references, links). Records already in the store can be referenced. `order` shuffles the insertion order
/// with a seed; `nil` keeps the snapshot's order.
enum StoreSeeder {
    static func insert(_ snapshot: RepairSnapshot, into container: ModelContainer, order seed: Int? = nil) throws {
        let context = ModelContext(container)
        var generator = SeededGenerator(seed: UInt64(seed ?? 0))  // LibraryMappingTests
        func ordered<T>(_ items: [T]) -> [T] { seed == nil ? items : items.shuffled(using: &generator) }

        var tags = Dictionary(
            try context.fetch(FetchDescriptor<DokumentumCore.Tag>()).map { ($0.instanceID, $0) },
            uniquingKeysWith: { a, _ in a })
        var correspondents = Dictionary(
            try context.fetch(FetchDescriptor<Correspondent>()).map { ($0.instanceID, $0) },
            uniquingKeysWith: { a, _ in a })
        var types = Dictionary(
            try context.fetch(FetchDescriptor<DocumentType>()).map { ($0.instanceID, $0) },
            uniquingKeysWith: { a, _ in a })
        var documents = Dictionary(
            try context.fetch(FetchDescriptor<Document>()).map { ($0.instanceID, $0) },
            uniquingKeysWith: { a, _ in a })

        for record in ordered(snapshot.metadata) {
            switch record.kind {
            case .tag:
                let tag = DokumentumCore.Tag(name: record.name, createdAt: record.createdAt)
                (tag.id, tag.instanceID, tag.mergedIntoID, tag.mergedAt) =
                    (record.id, record.instanceID, record.mergedIntoID, record.mergedAt)
                context.insert(tag)
                tags[record.instanceID] = tag
            case .correspondent:
                let correspondent = Correspondent(name: record.name, createdAt: record.createdAt)
                (correspondent.id, correspondent.instanceID, correspondent.mergedIntoID, correspondent.mergedAt) =
                    (record.id, record.instanceID, record.mergedIntoID, record.mergedAt)
                context.insert(correspondent)
                correspondents[record.instanceID] = correspondent
            case .documentType:
                let type = DocumentType(name: record.name, createdAt: record.createdAt)
                (type.id, type.instanceID, type.mergedIntoID, type.mergedAt) =
                    (record.id, record.instanceID, record.mergedIntoID, record.mergedAt)
                context.insert(type)
                types[record.instanceID] = type
            }
        }
        for record in snapshot.metadata where record.kind == .tag {
            tags[record.instanceID]?.parent = try record.parentInstanceID.map { try #require(tags[$0]) }
        }
        for record in ordered(snapshot.documents) {
            let document = Document(id: record.id, title: "Document", createdAt: record.createdAt)
            document.instanceID = record.instanceID
            context.insert(document)
            document.modifiedAt = record.modifiedAt
            (document.sourceRaw, document.textSourceRaw, document.processingStateRaw) =
                (record.sourceRaw, record.textSourceRaw, record.processingStateRaw)
            document.correspondent = try record.correspondent.map { try #require(correspondents[$0]) }
            document.documentType = try record.documentType.map { try #require(types[$0]) }
            document.tags = try record.tags.map { try #require(tags[$0]) }
            documents[record.instanceID] = document
        }
        for record in ordered(snapshot.blobs) {
            let linked = try record.linkedDocumentInstanceID.map { try #require(documents[$0]) }
            switch record.kind {
            case .file:
                let file = DocumentFile(
                    documentID: record.documentID, pdfData: Data("%PDF".utf8), createdAt: record.createdAt)
                file.instanceID = record.instanceID
                context.insert(file)
                file.document = linked
            case .thumbnail:
                let thumbnail = DocumentThumbnail(
                    documentID: record.documentID, imageData: Data([1, 2, 3]), createdAt: record.createdAt)
                thumbnail.instanceID = record.instanceID
                context.insert(thumbnail)
                thumbnail.document = linked
            case .text:
                let text = DocumentText(
                    documentID: record.documentID, extractedText: "Text", createdAt: record.createdAt)
                text.instanceID = record.instanceID
                context.insert(text)
                text.document = linked
            }
        }
        try context.save()
    }
}

/// The repair's full snapshot with each document row's `persistentModelID` and each blob's owner's, so the rows the
/// dedupe deleted can be left out (`CheckedRepair`).
struct KeyedRepairSnapshot {
    var documents: [(key: PersistentIdentifier, snapshot: DocumentSnapshot)]
    var metadata: [MetadataSnapshot]
    var blobs: [(owner: PersistentIdentifier?, snapshot: BlobSnapshot)]

    /// The snapshot without the document rows `keys` names and the blobs they link.
    func excluding(_ keys: Set<PersistentIdentifier>) -> RepairSnapshot {
        RepairSnapshot(
            documents: documents.filter { !keys.contains($0.key) }.map(\.snapshot), metadata: metadata,
            blobs: blobs.filter { $0.owner.map { !keys.contains($0) } ?? true }.map(\.snapshot))
    }
}

/// Builds the repair's full snapshot (every blob listed, linked ones too) from a store, for tests. The repair
/// itself reads the light form (`RepairStore`).
enum RepairSnapshotReader {
    static func full(of context: ModelContext) throws -> RepairSnapshot {
        try keyed(of: context).excluding([])
    }

    static func keyed(of context: ModelContext) throws -> KeyedRepairSnapshot {
        let documents = try context.fetch(FetchDescriptor<Document>()).map { document in
            (
                key: document.persistentModelID,
                snapshot: DocumentSnapshot(
                    instanceID: document.instanceID, id: document.id, createdAt: document.createdAt,
                    modifiedAt: document.modifiedAt, correspondent: document.correspondent?.instanceID,
                    documentType: document.documentType?.instanceID,
                    tags: Set((document.tags ?? []).map(\.instanceID)), sourceRaw: document.sourceRaw,
                    textSourceRaw: document.textSourceRaw, processingStateRaw: document.processingStateRaw)
            )
        }
        // Of copies of a tag, correspondent or type, the pick only, as the repair reads them (pklnx/dokumentum-legacy#331): the repair plans,
        // writes and checks the pick, never a hidden copy, and `RepairInvariants` compares each record with the one of
        // its `instanceID` after the run. `CheckedRepair` checks the hidden copies apart (`hiddenMetadataCopies`).
        var metadata = try MetadataCopies.picks(context.fetch(FetchDescriptor<Correspondent>())).map {
            MetadataSnapshot(
                kind: .correspondent, instanceID: $0.instanceID, id: $0.id, createdAt: $0.createdAt,
                mergedAt: $0.mergedAt, name: $0.name, mergedIntoID: $0.mergedIntoID)
        }
        metadata += try MetadataCopies.picks(context.fetch(FetchDescriptor<DocumentType>())).map {
            MetadataSnapshot(
                kind: .documentType, instanceID: $0.instanceID, id: $0.id, createdAt: $0.createdAt,
                mergedAt: $0.mergedAt, name: $0.name, mergedIntoID: $0.mergedIntoID)
        }
        metadata += try MetadataCopies.picks(context.fetch(FetchDescriptor<DokumentumCore.Tag>())).map {
            MetadataSnapshot(
                kind: .tag, instanceID: $0.instanceID, id: $0.id, createdAt: $0.createdAt, mergedAt: $0.mergedAt,
                name: $0.name, parentInstanceID: $0.parent?.instanceID, mergedIntoID: $0.mergedIntoID)
        }
        var blobs = try context.fetch(FetchDescriptor<DocumentFile>()).map {
            (
                owner: $0.document?.persistentModelID,
                snapshot: BlobSnapshot(
                    kind: .file, instanceID: $0.instanceID, createdAt: $0.createdAt, documentID: $0.documentID,
                    linkedDocumentInstanceID: $0.document?.instanceID)
            )
        }
        blobs += try context.fetch(FetchDescriptor<DocumentThumbnail>()).map {
            (
                owner: $0.document?.persistentModelID,
                snapshot: BlobSnapshot(
                    kind: .thumbnail, instanceID: $0.instanceID, createdAt: $0.createdAt, documentID: $0.documentID,
                    linkedDocumentInstanceID: $0.document?.instanceID)
            )
        }
        blobs += try context.fetch(FetchDescriptor<DocumentText>()).map {
            (
                owner: $0.document?.persistentModelID,
                snapshot: BlobSnapshot(
                    kind: .text, instanceID: $0.instanceID, createdAt: $0.createdAt, documentID: $0.documentID,
                    linkedDocumentInstanceID: $0.document?.instanceID)
            )
        }
        return KeyedRepairSnapshot(documents: documents, metadata: metadata, blobs: blobs)
    }
}
