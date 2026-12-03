import DokumentumKit
import Foundation
import SwiftData

/// Reads the repair's snapshot from a store (plan of pklnx/dokumentum-legacy#2, part 3).
///
/// **The light form: no linked blob is loaded.** SwiftData selects every column of a fetched entity (measured
/// on pklnx/dokumentum-legacy#29), and a fetch of `DocumentText` reads its text. So linked blobs are never fetched: each document's
/// `linkedBlobs` comes from its own row (`file != nil` and so on, which does not fire the relationship's
/// fault), and only blobs without a document are fetched (`WHERE t0.ZDOCUMENT IS NULL`). They are rare: in
/// flight, or orphans. `RepairSQLTests` records the SQL of a run and checks it. The planner treats both forms
/// alike (`RepairPropertyTests` in DokumentumKit).
///
/// **The re-check read covers only what a pass writes** (`touched(by:in:)`): every metadata record (few, and
/// chains need them all), the documents its operations name or that reference a merge's loser (found through the
/// `documents` of every row of the loser's `instanceID`, copies included, pklnx/dokumentum-legacy#331, then read by `instanceID`), and the
/// unlinked blobs it relinks. So the time from that read to the pass's save
/// grows with the pass, not with the archive. `RepairSQLTests` pins it.
///
/// Records sharing an `instanceID` (a copied record) keep the first one read, as `RepairPlan.apply` indexes
/// them, so a check and the write it allows meet the same record. Documents are read in `DocumentCopies.ordered`
/// order everywhere (the pick of an `instanceID` first, pklnx/dokumentum-legacy#339), and tags, correspondents and types in
/// `MetadataCopies.ordered` order (pklnx/dokumentum-legacy#331), so the plan, the apply and the check keep the same copy. A document or a
/// metadata record that is not the pick is never repaired (`sync-repair.md`); a merge still re-points the documents
/// that link a hidden copy of its loser, through their own picks.
public enum RepairStore {
    /// The light snapshot of the store as `context` sees it.
    public static func snapshot(in context: ModelContext) throws -> RepairSnapshot {
        try read(in: context).snapshot
    }

    /// Every document and metadata record, and the unlinked blobs: what a run plans on. `dedupe` holds **every**
    /// document row (copies included, not only the first of an `instanceID`) with its `DedupeSnapshot` and its
    /// `RowState`, from the same fetch: pass 6 plans on it (pklnx/dokumentum-legacy#362). The SQL is the same (`RepairSQLTests`,
    /// `DedupeSQLTests`). `metadataCopies` counts the copies of tags, correspondents and types on the same metadata
    /// fetch (pklnx/dokumentum-legacy#331): never resolved, only reported.
    static func read(in context: ModelContext) throws -> (
        snapshot: RepairSnapshot, records: RowRecords, dedupe: [DedupeRow], metadataCopies: MetadataCopies.Counts
    ) {
        var reader = Reader()
        reader.readsDedupeRows = true
        try reader.readMetadata(in: context)
        // Never `file`, `thumbnail` or `text`: prefetching them would load the blobs.
        var documents = FetchDescriptor<Document>()
        documents.relationshipKeyPathsForPrefetching = [\.correspondent, \.documentType, \.tags]
        for document in DocumentCopies.ordered(try context.fetch(documents)) { reader.add(document) }
        for file in try context.fetch(FetchDescriptor<DocumentFile>(predicate: #Predicate { $0.document == nil })) {
            reader.add(file)
        }
        for thumbnail in try context.fetch(
            FetchDescriptor<DocumentThumbnail>(predicate: #Predicate { $0.document == nil }))
        {
            reader.add(thumbnail)
        }
        for text in try context.fetch(FetchDescriptor<DocumentText>(predicate: #Predicate { $0.document == nil })) {
            reader.add(text)
        }
        let snapshot = reader.snapshot
        let copies = MetadataCopies.counts(
            tags: reader.fetched.tags, correspondents: reader.fetched.correspondents,
            documentTypes: reader.fetched.documentTypes, chains: MetadataChains(snapshot))
        return (snapshot, reader.records, reader.dedupe, copies)
    }

    /// What `plan` writes: every metadata record, the documents its operations name or that reference a merge's
    /// loser (by their `instanceID`s, the pick of each first), and the unlinked blobs it relinks. A blob linked
    /// meanwhile is not read, so its relink is skipped.
    static func touched(by plan: RepairPlan, in context: ModelContext) throws -> (
        snapshot: RepairSnapshot, records: RowRecords
    ) {
        var reader = Reader()
        try reader.readMetadata(in: context)
        var named: Set<UUID> = []
        var losers: [(MetadataKind, UUID)] = []
        var blobs: Set<UUID> = []
        for operation in plan.operations {
            switch operation {
            case .repoint(.correspondent(let document), _, _), .repoint(.documentType(let document), _, _),
                .repoint(.tag(let document), _, _):
                named.insert(document)
            case .mergeMetadata(let kind, let loser, _):
                losers.append((kind, loser))
            case .relink(let blob, let document):
                named.insert(document)
                blobs.insert(blob)
            case .repoint(.parent, _, _), .makeRoot, .revive:
                break
            }
        }
        // A merge's loser names its documents through its relationship, of **every row** of its `instanceID` (pklnx/dokumentum-legacy#331,
        // N1): a document that links a hidden copy of the loser is moved in the same pass, so the store ends where
        // `RepairPlan.apply` ends. They are read again by `instanceID`, so that of document copies sharing one the
        // pick (`DocumentCopies`) is moved and checked, as everywhere else (review A of pklnx/dokumentum-legacy#96, D2-1; review B, B-D3).
        for (kind, loser) in losers {
            let documents: [Document] =
                switch kind {
                case .correspondent:
                    reader.fetched.correspondents.filter { $0.instanceID == loser }.flatMap { $0.documents ?? [] }
                case .documentType:
                    reader.fetched.documentTypes.filter { $0.instanceID == loser }.flatMap { $0.documents ?? [] }
                case .tag: reader.fetched.tags.filter { $0.instanceID == loser }.flatMap { $0.documents ?? [] }
                }
            named.formUnion(documents.map(\.instanceID))
        }
        for document in try RowRecords.fetchDocuments(named, in: context) { reader.add(document) }
        if !blobs.isEmpty {
            let ids = Array(blobs)
            for file in try context.fetch(
                FetchDescriptor<DocumentFile>(
                    predicate: #Predicate { $0.document == nil && ids.contains($0.instanceID) }))
            {
                reader.add(file)
            }
            for thumbnail in try context.fetch(
                FetchDescriptor<DocumentThumbnail>(
                    predicate: #Predicate { $0.document == nil && ids.contains($0.instanceID) }))
            {
                reader.add(thumbnail)
            }
            for text in try context.fetch(
                FetchDescriptor<DocumentText>(
                    predicate: #Predicate { $0.document == nil && ids.contains($0.instanceID) }))
            {
                reader.add(text)
            }
        }
        return (reader.snapshot, reader.records)
    }

    /// Collects records and their snapshots, the first of an `instanceID` only, and keeps every metadata row read.
    private struct Reader {
        var records = RowRecords()
        /// Every tag, correspondent and type row of `readMetadata`, copies included (pklnx/dokumentum-legacy#331).
        var fetched: (tags: [Tag], correspondents: [Correspondent], documentTypes: [DocumentType]) = ([], [], [])
        var documents: [DocumentSnapshot] = []
        var metadata: [MetadataSnapshot] = []
        var blobs: [BlobSnapshot] = []
        /// Every document row, for pass 6; only when `readsDedupeRows`.
        var readsDedupeRows = false
        var dedupe: [DedupeRow] = []

        var snapshot: RepairSnapshot { RepairSnapshot(documents: documents, metadata: metadata, blobs: blobs) }

        mutating func readMetadata(in context: ModelContext) throws {
            let fetched = try RowRecords.fetchMetadata(in: context)
            self.fetched = fetched
            for tag in fetched.tags where records.add(tag) {
                metadata.append(
                    MetadataSnapshot(
                        kind: .tag, instanceID: tag.instanceID, id: tag.id, createdAt: tag.createdAt,
                        mergedAt: tag.mergedAt, name: tag.name, parentInstanceID: tag.parent?.instanceID,
                        mergedIntoID: tag.mergedIntoID))
            }
            for record in fetched.correspondents where records.add(record) {
                metadata.append(
                    MetadataSnapshot(
                        kind: .correspondent, instanceID: record.instanceID, id: record.id,
                        createdAt: record.createdAt, mergedAt: record.mergedAt, name: record.name,
                        mergedIntoID: record.mergedIntoID))
            }
            for record in fetched.documentTypes where records.add(record) {
                metadata.append(
                    MetadataSnapshot(
                        kind: .documentType, instanceID: record.instanceID, id: record.id,
                        createdAt: record.createdAt, mergedAt: record.mergedAt, name: record.name,
                        mergedIntoID: record.mergedIntoID))
            }
        }

        mutating func add(_ document: Document) {
            if readsDedupeRows { dedupe.append(DedupeStore.row(of: document)) }
            guard records.add(document) else { return }
            var linked: Set<BlobKind> = []
            // `!= nil` reads the link from the document row; it does not fire the blob's fault.
            if document.file != nil { linked.insert(.file) }
            if document.thumbnail != nil { linked.insert(.thumbnail) }
            if document.text != nil { linked.insert(.text) }
            documents.append(
                DocumentSnapshot(
                    instanceID: document.instanceID, id: document.id, createdAt: document.createdAt,
                    modifiedAt: document.modifiedAt, correspondent: document.correspondent?.instanceID,
                    documentType: document.documentType?.instanceID,
                    tags: Set((document.tags ?? []).map(\.instanceID)), sourceRaw: document.sourceRaw,
                    textSourceRaw: document.textSourceRaw, processingStateRaw: document.processingStateRaw,
                    linkedBlobs: linked))
        }

        mutating func add(_ file: DocumentFile) {
            guard records.add(file) else { return }
            blobs.append(blob(.file, file.instanceID, file.createdAt, file.documentID, file.document))
        }

        mutating func add(_ thumbnail: DocumentThumbnail) {
            guard records.add(thumbnail) else { return }
            blobs.append(
                blob(.thumbnail, thumbnail.instanceID, thumbnail.createdAt, thumbnail.documentID, thumbnail.document))
        }

        mutating func add(_ text: DocumentText) {
            guard records.add(text) else { return }
            blobs.append(blob(.text, text.instanceID, text.createdAt, text.documentID, text.document))
        }

        private func blob(
            _ kind: BlobKind, _ instanceID: UUID, _ createdAt: Date, _ documentID: UUID?, _ document: Document?
        )
            -> BlobSnapshot
        {
            BlobSnapshot(
                kind: kind, instanceID: instanceID, createdAt: createdAt, documentID: documentID,
                linkedDocumentInstanceID: document?.instanceID)
        }
    }
}
