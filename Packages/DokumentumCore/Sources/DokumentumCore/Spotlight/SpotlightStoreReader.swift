import DokumentumKit
import Foundation
import SwiftData

/// The Spotlight indexer's reads of the store (pklnx/dokumentum-legacy#13, plan §3), each synchronous in the context it is given, so
/// `SpotlightIndexerSQLTests` can record their SQL. The metadata comes from the light list query, never a blob; texts
/// and thumbnails are read by key, through the copy that is kept.
enum SpotlightStoreReader {
    /// How many documents one fetch of texts and thumbnails reads (as `SearchStoreReader.groupSize`): with the
    /// 500,000-byte text cap, at most 12.5 MB of text in memory at once.
    static let groupSize = 25

    /// What an item gets beyond the metadata.
    struct Contents: Sendable, Equatable {
        var text: String
        var thumbnail: Data?
    }

    /// Every document that is not in the trash, through the light list query (`StoreLibrarySource.read`'s fetches and
    /// mapping: no text, no blob). Of copies sharing an `instanceID`, the pick wins (`DocumentCopies.collapse`, pklnx/dokumentum-legacy#344):
    /// the copy modified last, and among equal dates the smaller token. The collapse is made among all rows, `.all` and
    /// `.trash`, before the mapping, so a document whose pick is trashed is not live, and an item holds the title, the
    /// dates and the `modifiedAt` of its own pick, which is also the copy `contents(of:)` reads first.
    static func documents(in context: ModelContext) throws -> [UUID: SpotlightDocument] {
        let summaries = DocumentCopies.collapse(
            try DocumentListQuery.fetch(.all, in: context) + DocumentListQuery.fetch(.trash, in: context))
        let snapshot = LibraryMapping.snapshot(
            documents: summaries, metadata: try StoreLibrarySource.metadata(in: context))
        let tree = TagTree(snapshot.tags)
        var documents: [UUID: SpotlightDocument] = [:]
        // `LibraryMapping.snapshot` maps the summaries one to one, in order, so the pairs hold: collapsing inside it
        // would shift them and give an item another document's `modifiedAt`.
        for (row, summary) in zip(snapshot.documents, summaries) where !row.isTrashed {
            let fields = SearchFields(row, tree: tree, unlistedTagNames: snapshot.unlistedTagNames)
            documents[row.instanceID] = SpotlightDocument(
                instanceID: row.instanceID, title: row.title, correspondent: fields.correspondent,
                documentType: fields.documentType, tagPaths: fields.tagPaths, documentDate: row.documentDate,
                createdAt: row.createdAt, modifiedAt: summary.modifiedAt, isInbox: row.isInbox, notes: fields.notes,
                serialNumber: fields.serialNumber)
        }
        return documents
    }

    /// The documents the history's changes belong to now, by `instanceID`: a text or thumbnail row by its link, a
    /// document row by itself. Rows that are gone or unlinked name nothing. Read by key, in groups.
    static func documentIDs(for changes: [SpotlightChange], in context: ModelContext) throws -> Set<UUID> {
        var texts: [PersistentIdentifier] = []
        var thumbnails: [PersistentIdentifier] = []
        var documents: [PersistentIdentifier] = []
        for change in changes {
            switch change {
            case .text(let id): texts.append(id)
            case .thumbnail(let id): thumbnails.append(id)
            case .document(let id): documents.append(id)
            }
        }
        var result: Set<UUID> = []
        for ids in groups(unique(texts)) {
            var descriptor = FetchDescriptor<DocumentText>(predicate: #Predicate { ids.contains($0.persistentModelID) })
            descriptor.relationshipKeyPathsForPrefetching = [\.document]
            for row in try context.fetch(descriptor) {
                if let document = row.document { result.insert(document.instanceID) }
            }
        }
        for ids in groups(unique(thumbnails)) {
            var descriptor = FetchDescriptor<DocumentThumbnail>(
                predicate: #Predicate { ids.contains($0.persistentModelID) })
            descriptor.relationshipKeyPathsForPrefetching = [\.document]
            for row in try context.fetch(descriptor) {
                if let document = row.document { result.insert(document.instanceID) }
            }
        }
        for ids in groups(unique(documents)) {
            let descriptor = FetchDescriptor<Document>(predicate: #Predicate { ids.contains($0.persistentModelID) })
            for document in try context.fetch(descriptor) { result.insert(document.instanceID) }
        }
        return result
    }

    /// The text and thumbnail of each of `ids` (at most `groupSize`) as the pick holds them **now** (`DocumentCopies`,
    /// pklnx/dokumentum-legacy#339: the copy modified last), read through its own relationships, by key (never cached per text row: when the
    /// pick goes, the next read gives the other copy's). **Each slot on its own falls back** (pklnx/dokumentum-legacy#344, N14, N8): when the
    /// pick's text is empty, or its thumbnail is missing or has no data, the first other copy, in pick order, with a
    /// non-empty text, or with a thumbnail with non-empty data, gives that slot, as the exporter does. A copy's blob is
    /// read only for an empty slot of the pick. When no copy has the slot, it is the pick's. A document that is gone is
    /// missing from the result.
    static func contents(of ids: [UUID], in context: ModelContext) throws -> [UUID: Contents] {
        var copies: [UUID: [Document]] = [:]
        var order: [UUID] = []
        // `fetchDocuments` gives each `instanceID`'s pick first, then its other copies in pick order.
        for document in try RowRecords.fetchDocuments(Set(ids), in: context) {
            if copies[document.instanceID] == nil { order.append(document.instanceID) }
            copies[document.instanceID, default: []].append(document)
        }
        var result: [UUID: Contents] = [:]
        for id in order {
            guard let rows = copies[id], let pick = rows.first else { continue }
            var text = pick.text?.extractedText ?? ""
            var thumbnail = pick.thumbnail?.imageData
            if text.isEmpty {
                for other in rows.dropFirst() {
                    if let fallback = other.text?.extractedText, !fallback.isEmpty {
                        text = fallback
                        break
                    }
                }
            }
            if thumbnail?.isEmpty ?? true {
                for other in rows.dropFirst() {
                    if let fallback = other.thumbnail?.imageData, !fallback.isEmpty {
                        thumbnail = fallback
                        break
                    }
                }
            }
            result[id] = Contents(text: text, thumbnail: thumbnail)
        }
        return result
    }

    private static func unique(_ ids: [PersistentIdentifier]) -> [PersistentIdentifier] {
        var seen: Set<PersistentIdentifier> = []
        return ids.filter { seen.insert($0).inserted }
    }

    private static func groups(_ ids: [PersistentIdentifier]) -> [[PersistentIdentifier]] {
        stride(from: 0, to: ids.count, by: groupSize).map { Array(ids[$0..<min($0 + groupSize, ids.count)]) }
    }
}
