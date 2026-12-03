import DokumentumKit
import Foundation
import SwiftData

/// The indexer's reads of the store, each synchronous in the context it is given, so `SearchIndexerSQLTests` can
/// record their SQL (plan of pklnx/dokumentum-legacy#7, Approach 6 and 7). Never a blob: the metadata comes from the list query, the
/// texts from `DocumentText` rows by key.
enum SearchStoreReader {
    /// How many text rows one fetch reads by identifier (Revision 1, N3): with the 500,000-byte cap, at most
    /// 12.5 MB of text in memory at once.
    static let groupSize = 25

    /// One text row as the index needs it.
    struct TextRow: Sendable {
        /// The linked document, with what `CopyOrder.pick` reads of it (pklnx/dokumentum-legacy#344): the owner of a text is the pick among
        /// the copies that link one.
        struct Owner: Sendable, Equatable {
            var instanceID: UUID
            var modifiedAt: Date
            var tiebreaker: UUID?
        }

        var id: PersistentIdentifier
        var text: String
        /// The linked document; `nil` for a text that arrived before its document.
        var document: Owner?
    }

    /// The metadata of every document, trashed ones included, through the light list query (T3). One row per
    /// `instanceID`, the pick (`StoreLibrarySource.read` collapses the union of `.all` and `.trash`, pklnx/dokumentum-legacy#344).
    static func metadata(in context: ModelContext) throws -> [UUID: SearchFields] {
        let snapshot = try StoreLibrarySource.read(in: context)
        let tree = TagTree(snapshot.tags)
        return Dictionary(
            snapshot.documents.map {
                ($0.instanceID, SearchFields($0, tree: tree, unlistedTagNames: snapshot.unlistedTagNames))
            }, uniquingKeysWith: { first, _ in first })
    }

    /// The identifiers of every text row, linked or not; no row is loaded.
    static func textIdentifiers(in context: ModelContext) throws -> [PersistentIdentifier] {
        try context.fetchIdentifiers(FetchDescriptor<DocumentText>())
    }

    /// The text rows of `ids` (at most `groupSize`), with their document prefetched. Rows deleted meanwhile are
    /// missing from the result.
    static func texts(_ ids: [PersistentIdentifier], in context: ModelContext) throws -> [TextRow] {
        guard !ids.isEmpty else { return [] }
        var descriptor = FetchDescriptor<DocumentText>(predicate: #Predicate { ids.contains($0.persistentModelID) })
        descriptor.relationshipKeyPathsForPrefetching = [\.document]
        return try context.fetch(descriptor).map { row in
            TextRow(
                id: row.persistentModelID, text: row.extractedText,
                document: row.document.map {
                    TextRow.Owner(instanceID: $0.instanceID, modifiedAt: $0.modifiedAt, tiebreaker: $0.tiebreaker)
                })
        }
    }

    /// The copy whose text the index holds for one `instanceID`, as the copies say now (pklnx/dokumentum-legacy#344, review B2): the pick among
    /// the copies that link a text row. A **narrow fallback**: the importer links a text row at import, so this steps
    /// over a copy only when its text row has not arrived yet, not over a copy whose text is empty.
    struct OwnerChoice: Sendable, Equatable {
        var instanceID: UUID
        var text: PersistentIdentifier
        var modifiedAt: Date
        var tiebreaker: UUID?
    }

    /// **The light read of the owner decision** (pklnx/dokumentum-legacy#344, review B2): the `Document` rows of the `instanceID`s of
    /// `documents` and of `instances`, with their text link (`text?.persistentModelID`, as `linkedTexts` reads it), and
    /// **never a text row**. One choice per `instanceID` with at least one copy that links a text. Read in groups of
    /// `DocumentCopies.groupSize`; a document that is gone names nothing. `owners` are the text rows the index holds now
    /// per `instanceID`: among copies equal in the pick's key (legacy rows without tokens), the current owner stays, as
    /// `Contents.upsert` keeps it, because the index has no fetch order.
    static func ownerChoices(
        ofDocuments documents: [PersistentIdentifier], instances: [UUID], owners: [UUID: PersistentIdentifier],
        in context: ModelContext
    ) throws -> [OwnerChoice] {
        var wanted = Set(instances)
        for start in stride(from: 0, to: documents.count, by: DocumentCopies.groupSize) {
            let ids = Array(documents[start..<min(start + DocumentCopies.groupSize, documents.count)])
            for document in try context.fetch(
                FetchDescriptor<Document>(predicate: #Predicate { ids.contains($0.persistentModelID) }))
            {
                wanted.insert(document.instanceID)
            }
        }
        guard !wanted.isEmpty else { return [] }
        var copies: [UUID: [(document: Document, text: PersistentIdentifier)]] = [:]
        for document in try DocumentCopies.fetchAll(wanted, in: context) {
            if let text = document.text?.persistentModelID {
                copies[document.instanceID, default: []].append((document, text))
            }
        }
        return copies.compactMap { instanceID, linking in
            var linking = linking
            if let current = owners[instanceID], let at = linking.firstIndex(where: { $0.text == current }) {
                linking.insert(linking.remove(at: at), at: 0)
            }
            guard let index = CopyOrder.pick(linking.map { DocumentCopies.copy($0.document) }) else { return nil }
            let (document, text) = linking[index]
            return OwnerChoice(
                instanceID: instanceID, text: text, modifiedAt: document.modifiedAt, tiebreaker: document.tiebreaker)
        }
    }

    /// The text rows that the documents `ids` link now.
    static func linkedTexts(ofDocuments ids: [PersistentIdentifier], in context: ModelContext) throws
        -> [PersistentIdentifier]
    {
        guard !ids.isEmpty else { return [] }
        let documents = try context.fetch(
            FetchDescriptor<Document>(predicate: #Predicate { ids.contains($0.persistentModelID) }))
        return documents.compactMap { $0.text?.persistentModelID }
    }
}
