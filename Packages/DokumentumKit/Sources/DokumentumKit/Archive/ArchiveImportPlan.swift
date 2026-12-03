import Foundation

/// The decisions of the backup import (pklnx/dokumentum-legacy#268, part 1), pure: what happens to each record of an archive folder
/// (`ArchiveFolder`) in a store that holds the given records. The store layer (DokumentumCore `ArchiveImporter`) reads
/// the snapshots, asks here, and inserts; it asks again in the same synchronous step as each save, because sync can
/// change the store between the summary and the write.
///
/// **Restore = insert what is missing; never change a field of an existing record.**
/// - **Presence is by `instanceID`, and for documents also by `id`** (pklnx/dokumentum-legacy#381). An archive document whose `id` the store
///   holds under another `instanceID` is a copy of a document the store has (#32's model): skipped and listed, also
///   when its values differ (maintainer decision of 2026-11-22), so a re-import never brings back a copy the dedupe
///   deleted. Tags, correspondents, document types and saved views stay by `instanceID` only (the dedupe never deletes
///   them).
/// - **A document is one unit with its file and text** (`unit`), and **the archive's documents of one `id` are one
///   group** (`groups`): decided together and saved in one save, so a kill never leaves part of a group behind.
/// - **Tags, correspondents and document types use the existing record of the same name** (`metadata`).
/// - **A saved view's filter** is rewritten only where a chip names a record that was mapped (`filter`).
public enum ArchiveImportPlan {
    // MARK: - Metadata

    /// What happens to one tag, correspondent or document type of the archive.
    public enum MetadataDecision: Hashable, Sendable {
        /// The store has a record of its kind with this `instanceID`: skipped, never updated; references link it.
        case present
        /// Not inserted: the store's record with this `instanceID` stands for it (a live record of the same name, or,
        /// for a tombstone, the record its chain's end was mapped to). References link that record, which keeps every
        /// field.
        case used(UUID)
        /// Not inserted: an archive tag that this run inserts (its `instanceID`) stands for it. Two archive parents
        /// that end at one parent each brought a child of this name; only the first is inserted.
        case joined(UUID)
        /// Inserted as archived; for a tag, under the record its parent ended at (`nil`: a root).
        case insert(parent: UUID?)
    }

    /// An archive record that uses a live store record of the same name.
    public struct UsedRecord: Hashable, Sendable {
        public var kind: MetadataKind
        /// The archive record's `instanceID`.
        public var archive: UUID
        /// The store record's `instanceID`.
        public var store: UUID
        /// The store record's name, as stored.
        public var name: String

        public init(kind: MetadataKind, archive: UUID, store: UUID, name: String) {
            self.kind = kind
            self.archive = archive
            self.store = store
            self.name = name
        }
    }

    /// The decisions for one kind.
    public struct Metadata: Sendable, Equatable {
        public var kind: MetadataKind
        /// By the archive record's `instanceID`; of copies sharing one, the oldest decides (the format's rule).
        public var decisions: [UUID: MetadataDecision] = [:]
        /// The records to insert, in keeper order (`createdAt`, then `instanceID`).
        public var inserts: [UUID] = []
        /// The live archive records that use a live store record of the same name, in keeper order.
        public var used: [UsedRecord] = []

        public init(kind: MetadataKind) {
            self.kind = kind
        }

        /// The `instanceID` that stands for the archive record after this kind's save: its own when it is present or
        /// inserted, the other record's when it was mapped. `nil` for a record the archive does not hold.
        public func target(of archiveInstanceID: UUID) -> UUID? {
            switch decisions[archiveInstanceID] {
            case .present, .insert: archiveInstanceID
            case .used(let other), .joined(let other): other
            case nil: nil
            }
        }

        /// The other record when the archive record was mapped to one; `nil` when it stands for itself or is not in
        /// the archive. What a saved view's chip is rewritten to.
        public func mapped(_ archiveInstanceID: UUID) -> UUID? {
            switch decisions[archiveInstanceID] {
            case .used(let other), .joined(let other): other
            case .present, .insert, nil: nil
            }
        }
    }

    /// The decisions for the archive's records of `kind` (`archive`, every record of that kind in the folder,
    /// tombstones included) in a store that holds `store` (every record of that kind, tombstones included). `chainEnd`
    /// resolves an archive tombstone inside the archive (`ArchiveFolder.chainEnd(of:)`).
    ///
    /// For each archive record, in this order:
    /// 1. **Present:** a store record with its `instanceID`.
    /// 2. **Same name** (a live archive record only): the first live store record in keeper order whose
    ///    `MetadataName.normalized` name equals its own; an empty normalized name never matches. This is the rule of
    ///    `RepairPlanner.mergeSameNames`: correspondents and document types among all live store records, tags only
    ///    under the same parent, **top down from the roots**: among the live store tags whose parent is the record
    ///    the archive tag's own parent ended at (none for a root). Under a parent this run inserts the store has
    ///    nothing to match. A tag in an archive cycle, or whose parent the archive lacks, is never reached from a root
    ///    and is inserted (without a parent when the archive lacks it).
    /// 3. **Otherwise inserted.** Two archive records of one name with no store match are both inserted, as the
    ///    exporting store held them, with one exception: when two **different** archive parents ended at one parent
    ///    and each brings a child of one name, only the first is inserted and the second is `joined` to it, so the
    ///    repair finds nothing to merge under that parent.
    ///
    /// **Tombstones.** A store tombstone is never a match. An archive tombstone is never name-matched: when its chain
    /// ends at a live archive record that was mapped (`used` or `joined`), it is not inserted and maps to the same
    /// record (inserted, its chain would end missing in the store and the repair would revive it); otherwise (the end
    /// present or inserted, missing, or a loop) it is inserted as archived.
    public static func metadata(
        kind: MetadataKind, archive: [MetadataSnapshot], chainEnd: (UUID) -> RepairChainEnd?,
        store: [MetadataSnapshot]
    ) -> Metadata {
        var chainEnds: [UUID: RepairChainEnd] = [:]
        for record in archive where record.kind == kind && !record.isLive {
            chainEnds[record.instanceID] = chainEnd(record.instanceID)
        }
        var resolver = MetadataResolver(kind: kind, archive: archive, store: store, chainEnds: chainEnds)
        return resolver.resolveAll()
    }

    /// `metadata(kind:archive:chainEnd:store:)` for a folder.
    public static func metadata(kind: MetadataKind, in folder: ArchiveFolder, store: [MetadataSnapshot]) -> Metadata {
        metadata(
            kind: kind, archive: folder.metadata(kind), chainEnd: { folder.chainEnd(of: $0) },
            store: store.filter { $0.kind == kind })
    }

    // MARK: - Documents

    /// What the store holds of documents and their blobs, as far as the units read it.
    public struct StoreDocuments: Sendable, Equatable {
        /// Every document's `instanceID`, with whether it is in the Trash here (`deletedAt` set; of copies sharing an
        /// `instanceID`, the pick's).
        public var documents: [UUID: Bool]
        /// Every document `id` the store holds, with whether every entry of it is in the Trash here. An entry is one
        /// pick per `instanceID` (`DocumentCopies`), as the readers show them.
        public var ids: [UUID: Bool]
        /// The `instanceID`s of every `DocumentFile` and `DocumentText`, and of those an earlier member of the
        /// document's group inserts in the same save.
        public var files: Set<UUID>
        public var texts: Set<UUID>

        public init(
            documents: [UUID: Bool] = [:], ids: [UUID: Bool] = [:], files: Set<UUID> = [], texts: Set<UUID> = []
        ) {
            self.documents = documents
            self.ids = ids
            self.files = files
            self.texts = texts
        }
    }

    /// What happens to one document of the archive, with its file and text: one unit, decided by the document's
    /// `instanceID` first and then by its `id`.
    public enum Unit: String, Hashable, Sendable {
        /// Absent: inserted with its file, text and a fresh thumbnail (unless its PDF proves damaged).
        case insert
        /// The store has a document with this `instanceID`: skipped, never updated and never given a file or a text,
        /// even if it has none.
        case present
        /// Present, in the Trash here, while the archive's document is not trashed: skipped, with a count of its own.
        case presentInTrash
        /// The store has no document with this `instanceID` but one with this `id`: another copy of the same document
        /// (pklnx/dokumentum-legacy#381). Skipped, also when it differs, and listed with `present`.
        case anotherCopy
        /// `anotherCopy`, while every entry of the `id` is in the Trash here and the archive's document is not
        /// trashed: listed with `presentInTrash`.
        case anotherCopyInTrash
        /// Absent, but a `DocumentFile` or `DocumentText` with the archive's `instanceID` exists (it can be transient:
        /// a blob can sync in before its document): not inserted, nothing linked.
        case conflict
        /// Another document folder of the archive with the same `instanceID` comes first (an export writes one per
        /// `instanceID`): not inserted.
        case duplicate
    }

    /// The unit of one archive document in a store that holds `store`. `isFirstOfItsInstance` is `false` for a
    /// document whose `instanceID` an earlier folder of the archive has (`groups`). In this order: a duplicate, the
    /// `instanceID` present, the `id` present under another `instanceID`, a conflict of its file or text, insert.
    public static func unit(
        for record: ArchiveDocumentRecord, isFirstOfItsInstance: Bool = true, store: StoreDocuments
    ) -> Unit {
        guard isFirstOfItsInstance else { return .duplicate }
        if let isTrashedHere = store.documents[record.instanceID] {
            return isTrashedHere && record.deletedAt == nil ? .presentInTrash : .present
        }
        if let everyEntryTrashed = store.ids[record.id] {
            return everyEntryTrashed && record.deletedAt == nil ? .anotherCopyInTrash : .anotherCopy
        }
        if let file = record.file, store.files.contains(file.instanceID) { return .conflict }
        if let text = record.text, store.texts.contains(text.instanceID) { return .conflict }
        return .insert
    }

    /// One archive document in import order, with whether it is the first of its `instanceID`.
    public typealias OrderedDocument = (document: ArchiveFolder.Document, isFirst: Bool)

    /// The archive's documents in the order they are imported, as groups of one `id` (pklnx/dokumentum-legacy#381).
    ///
    /// - **The plain order** is oldest first: `createdAt`, then `instanceID`, then the folder's path. `isFirst` is set
    ///   on it: of two folders with one `instanceID`, the older one counts and the other is a duplicate, even when
    ///   grouping hands the other one its turn first (two folders of one `instanceID` under two `id`s).
    /// - **A group** holds every document of one `id`, in plain order, and takes the place of its oldest member.
    public static func groups(_ documents: [ArchiveFolder.Document]) -> [[OrderedDocument]] {
        var seen: Set<UUID> = []
        let plain: [OrderedDocument] = documents.sorted { lhs, rhs in
            let (l, r) = (lhs.record, rhs.record)
            if l.createdAt != r.createdAt { return l.createdAt < r.createdAt }
            if l.instanceID != r.instanceID { return l.instanceID.uuidString < r.instanceID.uuidString }
            return lhs.path < rhs.path
        }
        .map { ($0, seen.insert($0.record.instanceID).inserted) }
        var groups: [[OrderedDocument]] = []
        var index: [UUID: Int] = [:]
        for entry in plain {
            if let at = index[entry.document.record.id] {
                groups[at].append(entry)
            } else {
                index[entry.document.record.id] = groups.count
                groups.append([entry])
            }
        }
        return groups
    }

    /// The archive's documents in the order they are imported: `groups` one after another.
    public static func order(_ documents: [ArchiveFolder.Document]) -> [OrderedDocument] {
        groups(documents).flatMap { $0 }
    }

    // MARK: - Saved views

    /// What the import writes as an inserted saved view's `filter`.
    public enum Filter: Hashable, Sendable {
        /// No chip names a mapped record: the stored string, byte for byte.
        case verbatim(String)
        /// A chip named a mapped record: that chip's `id` is the store record's `instanceID` now, and chips that end
        /// at the same record are one. Written through `SavedViewCriteria.storedValue`.
        case rewritten(String)
        /// The filter reads as `.newer` or `.unreadable`, so it cannot be rewritten safely: the stored string, byte
        /// for byte, and counted. If it names a mapped record, it reads `missingReference` once a later build can
        /// read it.
        case unreadable(String)

        /// The string to store.
        public var storedValue: String {
            switch self {
            case .verbatim(let value), .rewritten(let value), .unreadable(let value): value
            }
        }
    }

    /// The filter of an inserted view. `mapped` gives the `instanceID` an archive tag, correspondent or document type
    /// was mapped to (`Metadata.mapped`), or `nil` when it stands for itself.
    ///
    /// The filter is read with `SavedViewCriteria.init(reading:tokens:)`, never the capped initializer, so a stored
    /// filter over a cap is rewritten, not dropped.
    public static func filter(_ stored: String, mapped: (MetadataKind, UUID) -> UUID?) -> Filter {
        guard case .filter(let criteria) = SavedViewFilter(storedValue: stored) else { return .unreadable(stored) }
        var changed = false
        var tokens: [SavedViewCriteria.Token] = []
        func add(_ token: SavedViewCriteria.Token) {
            if !tokens.contains(token) { tokens.append(token) }
        }
        for token in criteria.tokens {
            switch token {
            case .tag(let id):
                if mapped(.tag, id) != nil { changed = true }
                add(.tag(mapped(.tag, id) ?? id))
            case .correspondent(let id):
                if mapped(.correspondent, id) != nil { changed = true }
                add(.correspondent(mapped(.correspondent, id) ?? id))
            case .documentType(let id):
                if mapped(.documentType, id) != nil { changed = true }
                add(.documentType(mapped(.documentType, id) ?? id))
            case .inbox, .favorites:
                // Kept as stored, a repeated one too: only chips that name a record are rewritten.
                tokens.append(token)
            }
        }
        guard changed else { return .verbatim(stored) }
        return .rewritten(SavedViewCriteria(reading: criteria.text, tokens: tokens).storedValue)
    }
}

// MARK: - The metadata resolver

/// Resolves the archive's records of one kind against the store's (`ArchiveImportPlan.metadata`).
private struct MetadataResolver {
    private struct NameKey: Hashable {
        var parent: UUID?
        var name: String
    }

    let kind: MetadataKind
    /// Where each archive tombstone's chain ends inside the archive.
    let chainEnds: [UUID: RepairChainEnd]
    /// The archive's records, one per `instanceID` (the oldest copy), in keeper order.
    private let archive: [MetadataSnapshot]
    private let archiveByInstance: [UUID: MetadataSnapshot]
    private let storeInstances: Set<UUID>
    /// The first live store record in keeper order per parent and normalized name; correspondents and document types
    /// have no parent.
    private var storeByName: [NameKey: MetadataSnapshot] = [:]
    /// The first tag this run inserts per target parent and normalized name, with its archive parent.
    private var insertedByName: [NameKey: (archiveParent: UUID?, instanceID: UUID)] = [:]
    private var result: ArchiveImportPlan.Metadata
    private var visiting: Set<UUID> = []

    init(
        kind: MetadataKind, archive: [MetadataSnapshot], store: [MetadataSnapshot],
        chainEnds: [UUID: RepairChainEnd]
    ) {
        self.kind = kind
        self.chainEnds = chainEnds
        self.result = ArchiveImportPlan.Metadata(kind: kind)
        var oldest: [UUID: MetadataSnapshot] = [:]
        for record in archive where record.kind == kind {
            if let kept = oldest[record.instanceID], kept.createdAt <= record.createdAt { continue }
            oldest[record.instanceID] = record
        }
        self.archiveByInstance = oldest
        self.archive = RepairPlanner.keeperOrder(Array(oldest.values))
        var seen: Set<UUID> = []
        // Of store copies sharing an `instanceID` the first given counts, as the repair reads them (`RowRecords`).
        let records = store.filter { $0.kind == kind && seen.insert($0.instanceID).inserted }
        self.storeInstances = seen
        for record in RepairPlanner.keeperOrder(records.filter(\.isLive)) {
            let name = MetadataName.normalized(record.name)
            guard !name.isEmpty else { continue }
            let key = NameKey(parent: kind == .tag ? record.parentInstanceID : nil, name: name)
            if storeByName[key] == nil { storeByName[key] = record }
        }
    }

    mutating func resolveAll() -> ArchiveImportPlan.Metadata {
        for record in archive { _ = resolve(record) }
        result.inserts = archive.map(\.instanceID).filter {
            if case .insert = result.decisions[$0] { true } else { false }
        }
        return result
    }

    private mutating func resolve(_ record: MetadataSnapshot) -> ArchiveImportPlan.MetadataDecision {
        if let decided = result.decisions[record.instanceID] { return decided }
        let decision = decide(record)
        result.decisions[record.instanceID] = decision
        if case .used(let store) = decision, record.isLive, let name = storeName(store) {
            result.used.append(.init(kind: kind, archive: record.instanceID, store: store, name: name))
        }
        return decision
    }

    private func storeName(_ instanceID: UUID) -> String? {
        storeByName.values.first { $0.instanceID == instanceID }?.name
    }

    private mutating func decide(_ record: MetadataSnapshot) -> ArchiveImportPlan.MetadataDecision {
        if storeInstances.contains(record.instanceID) { return .present }
        // While a record is being decided it is not asked again (a parent cycle, or a chain and a parent that lead
        // back to it): see the two `visiting` checks below.
        visiting.insert(record.instanceID)
        defer { visiting.remove(record.instanceID) }

        // A tombstone whose chain ends at a mapped record is decided by its chain alone, before its parent is looked
        // at: it is not inserted, so its parent does not matter, and a parent cycle is never entered through it. Its
        // children are then decided under the record the chain ends at, by the same-name rule, in either order (pklnx/dokumentum-legacy#289).
        if !record.isLive, case .live(let end)? = chainEnds[record.instanceID], let live = archiveByInstance[end],
            !visiting.contains(end)
        {
            switch resolve(live) {
            case .used(let other): return .used(other)
            case .joined(let other): return .joined(other)
            case .present, .insert: break
            }
        }

        // Where the parent ended: `reached` is false for a tag whose parent the archive lacks or that sits in a cycle.
        var parentTarget: UUID?
        var parentInStore = true
        var reached = true
        if kind == .tag, let parentID = record.parentInstanceID {
            if let parent = archiveByInstance[parentID], !visiting.contains(parentID) {
                switch resolve(parent) {
                case .present:
                    parentTarget = parentID
                case .used(let other):
                    parentTarget = other
                case .joined(let other):
                    (parentTarget, parentInStore) = (other, false)
                case .insert:
                    (parentTarget, parentInStore) = (parentID, false)
                }
            } else if archiveByInstance[parentID] != nil {
                // In a cycle: the record that is being decided further up becomes the parent, as stored.
                (parentTarget, parentInStore, reached) = (parentID, false, false)
            } else {
                (parentTarget, parentInStore, reached) = (nil, false, false)
            }
        }

        guard record.isLive else { return .insert(parent: parentTarget) }

        let name = MetadataName.normalized(record.name)
        guard reached, !name.isEmpty else { return .insert(parent: parentTarget) }
        let key = NameKey(parent: parentTarget, name: name)
        if parentInStore, let match = storeByName[key] { return .used(match.instanceID) }
        if kind == .tag {
            if let first = insertedByName[key] {
                if first.archiveParent != record.parentInstanceID { return .joined(first.instanceID) }
            } else {
                insertedByName[key] = (record.parentInstanceID, record.instanceID)
            }
        }
        return .insert(parent: parentTarget)
    }
}

// MARK: - Integrity

/// The checks of an archive folder before the import (pklnx/dokumentum-legacy#268, part 1). Pure: the store layer reads the files and
/// hashes them.
public enum ArchiveIntegrity {
    /// Why a folder is not imported at all.
    public enum Refusal: Error, Equatable, Sendable {
        /// A `….partial` folder, or a manifest that is not `complete: true`: an export that was stopped.
        case incomplete
        /// No `manifest.json`, or a manifest of another format: not an archive folder (the user may have picked a
        /// folder inside one).
        case notAnArchive
        /// A higher major version than this build reads.
        case newerVersion(String)
        /// A JSON file of the folder (its path in the folder) does not decode.
        case unreadable(String)
    }

    /// Reads the folder at `url`, choosing the refusal by the folder's kind first: `ArchiveFolder.read` calls a
    /// folder without `manifest.json` incomplete, which would tell the user of any wrong folder to export again.
    public static func read(at url: URL) throws(Refusal) -> ArchiveFolder {
        guard !url.lastPathComponent.hasSuffix(ArchiveFormat.partialSuffix) else { throw .incomplete }
        guard FileManager.default.fileExists(atPath: url.appending(path: ArchiveFormat.manifestFile).path) else {
            throw .notAnArchive
        }
        do {
            return try ArchiveFolder.read(at: url)
        } catch let error as ArchiveFolder.ReadError {
            switch error {
            case .incomplete: throw .incomplete
            case .notAnArchive: throw .notAnArchive
            case .newerVersion(let version): throw .newerVersion(version)
            case .unreadable(let path): throw .unreadable(path)
            }
        } catch {
            throw .unreadable(ArchiveFormat.manifestFile)
        }
    }

    /// Why a document of the archive is damaged: it is listed and never inserted, the rest is imported.
    public enum Damage: String, Hashable, Sendable {
        /// `document.json` names a checksum, but the folder has no `document.pdf`.
        case missingPDF
        /// The folder has a `document.pdf` that `document.json` does not describe (no `file`, `pdfSHA256` or
        /// `pdfByteCount`), so it cannot be checked.
        case undescribedPDF
        /// `document.pdf` could not be read.
        case unreadablePDF
        /// `document.pdf` has another size than `pdfByteCount`.
        case byteCount
        /// `document.pdf` has another SHA-256 than `pdfSHA256`.
        case checksum
        /// `text.txt` could not be read as UTF-8.
        case unreadableText
    }

    /// What the folder's listing alone shows of a document, before a byte is read.
    public static func damage(of document: ArchiveFolder.Document) -> Damage? {
        let record = document.record
        if document.pdf == nil { return record.pdfSHA256 != nil || record.pdfByteCount != nil ? .missingPDF : nil }
        if record.file == nil || record.pdfSHA256 == nil || record.pdfByteCount == nil { return .undescribedPDF }
        return nil
    }

    /// `document.pdf` as read against `document.json`: its size, then its SHA-256 (64 lowercase hex characters).
    public static func damage(of record: ArchiveDocumentRecord, pdfByteCount: Int, pdfSHA256: String) -> Damage? {
        if record.pdfByteCount != pdfByteCount { return .byteCount }
        if record.pdfSHA256 != pdfSHA256 { return .checksum }
        return nil
    }

    /// A count of `manifest.json` that the folder does not hold.
    public struct CountMismatch: Hashable, Sendable {
        public enum Kind: String, Hashable, Sendable, CaseIterable {
            case documents, trash, tags, correspondents, documentTypes, savedViews
        }

        public var kind: Kind
        public var manifest: Int
        public var found: Int

        public init(kind: Kind, manifest: Int, found: Int) {
            self.kind = kind
            self.manifest = manifest
            self.found = found
        }
    }

    /// The manifest's `counts` against the folders in `documents/` and `trash/` and the entries of each metadata
    /// file; empty for a folder as an export wrote it.
    public static func countMismatches(in folder: ArchiveFolder) -> [CountMismatch] {
        let counts = folder.manifest.counts
        let found: [(CountMismatch.Kind, Int, Int)] = [
            (.documents, counts.documents, folder.documents.count { !$0.isInTrash }),
            (.trash, counts.trash, folder.documents.count { $0.isInTrash }),
            (.tags, counts.tags, folder.tags.count),
            (.correspondents, counts.correspondents, folder.correspondents.count),
            (.documentTypes, counts.documentTypes, folder.documentTypes.count),
            (.savedViews, counts.savedViews, folder.savedViews.count),
        ]
        return found.filter { $0.1 != $0.2 }.map { CountMismatch(kind: $0.0, manifest: $0.1, found: $0.2) }
    }

    /// The entities of the folder's records.
    public enum Entity: String, Hashable, Sendable, CaseIterable {
        case document, file, text, tag, correspondent, documentType, savedView
    }

    /// An `instanceID` that more than one record of an entity has inside the folder. An export writes one record per
    /// `instanceID`, so a folder as an export wrote it has none.
    public struct DuplicateInstance: Hashable, Sendable {
        public var entity: Entity
        public var instanceID: UUID

        public init(entity: Entity, instanceID: UUID) {
            self.entity = entity
            self.instanceID = instanceID
        }
    }

    /// Every duplicate `instanceID` inside the folder, by entity and then `instanceID`.
    public static func duplicateInstances(in folder: ArchiveFolder) -> [DuplicateInstance] {
        func duplicates(_ entity: Entity, _ ids: [UUID]) -> [DuplicateInstance] {
            var counts: [UUID: Int] = [:]
            for id in ids { counts[id, default: 0] += 1 }
            return counts.filter { $0.value > 1 }.keys.sorted { $0.uuidString < $1.uuidString }
                .map { DuplicateInstance(entity: entity, instanceID: $0) }
        }
        return duplicates(.document, folder.documents.map(\.record.instanceID))
            + duplicates(.file, folder.documents.compactMap(\.record.file?.instanceID))
            + duplicates(.text, folder.documents.compactMap(\.record.text?.instanceID))
            + duplicates(.tag, folder.tags.map(\.instanceID))
            + duplicates(.correspondent, folder.correspondents.map(\.instanceID))
            + duplicates(.documentType, folder.documentTypes.map(\.instanceID))
            + duplicates(.savedView, folder.savedViews.map(\.instanceID))
    }
}

// MARK: - The summary

/// One document of the archive in a list of the summary or the result.
public struct ArchiveImportItem: Hashable, Sendable {
    public var instanceID: UUID
    public var title: String
    /// The document's folder in the archive, `documents/<name>` or `trash/<name>`.
    public var path: String

    public init(instanceID: UUID, title: String, path: String) {
        self.instanceID = instanceID
        self.title = title
        self.path = path
    }

    public init(_ document: ArchiveFolder.Document) {
        self.init(instanceID: document.record.instanceID, title: document.record.title, path: document.path)
    }
}

/// A damaged document of the archive, with the reason.
public struct ArchiveImportDamage: Hashable, Sendable {
    public var item: ArchiveImportItem
    public var reason: ArchiveIntegrity.Damage

    public init(item: ArchiveImportItem, reason: ArchiveIntegrity.Damage) {
        self.item = item
        self.reason = reason
    }
}

/// What an import of a folder would do, for the user to confirm (pklnx/dokumentum-legacy#268, part 1): counted from the folder and the store
/// as the check read them. The write decides again, so its result can differ when sync changed the store meanwhile.
public struct ArchiveImportSummary: Sendable, Equatable {
    /// Documents that would be inserted.
    public var new = 0
    /// Documents whose `instanceID` the store has, or whose `id` it has under another `instanceID`
    /// (`Unit.anotherCopy`): skipped, never overwritten, also when they differ.
    public var present: [ArchiveImportItem] = []
    /// Present and in the Trash here, while the archive's document is not trashed: skipped. With
    /// `Unit.anotherCopyInTrash`: every entry of its `id` is in the Trash here.
    public var presentInTrash: [ArchiveImportItem] = []
    /// Of `present` and `presentInTrash`, the documents skipped by their `id` (`Unit.anotherCopy`,
    /// `.anotherCopyInTrash`). Logged only; the lists do not tell them apart.
    public var anotherCopies = 0
    /// Damaged documents: never inserted.
    public var damaged: [ArchiveImportDamage] = []
    /// Documents whose file or text record the store already has under another document: not inserted.
    public var conflicts: [ArchiveImportItem] = []
    /// Further document folders of an `instanceID` the archive holds twice: not inserted.
    public var duplicates: [ArchiveImportItem] = []
    /// The store's tags, correspondents and document types that archive records of the same name would use.
    public var used: [ArchiveImportPlan.UsedRecord] = []
    /// Tags, correspondents, document types and saved views that would be inserted.
    public var newTags = 0
    public var newCorrespondents = 0
    public var newDocumentTypes = 0
    public var newSavedViews = 0
    /// References the folder cannot resolve (`ArchiveFolder.unresolved`): reported, and imported without them.
    public var unresolved: [ArchiveFolder.Reference] = []
    /// Counts of the manifest the folder does not hold: reported.
    public var countMismatches: [ArchiveIntegrity.CountMismatch] = []
    /// `instanceID`s the folder holds more than once: reported; the first record of each counts.
    public var duplicateInstances: [ArchiveIntegrity.DuplicateInstance] = []

    public init() {}

    /// The store records used, one per record, by kind.
    public func usedRecords(_ kind: MetadataKind) -> [ArchiveImportPlan.UsedRecord] {
        var seen: Set<UUID> = []
        return used.filter { $0.kind == kind && seen.insert($0.store).inserted }
    }
}
