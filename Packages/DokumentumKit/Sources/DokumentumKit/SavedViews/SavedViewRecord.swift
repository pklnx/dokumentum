import Foundation

/// A saved view as the sidebar and the list see it (pklnx/dokumentum-legacy#15, part 4): its name, its place in the order and what its
/// stored criteria mean in this archive now. Core maps the store's records to it (`LibraryMapping`).
public struct SavedViewRecord: Sendable, Hashable, Identifiable {
    /// What a view's `filter` gives in this build and this archive.
    public enum Content: Sendable, Hashable {
        /// The criteria as the search's chips, every tag, correspondent and type resolved to its live record (a merged
        /// tombstone follows its `mergedIntoID` chain), and the text.
        case search(text: String, tokens: [SearchToken])
        /// A chip names a tag, correspondent or type that is not in the archive: deleted, or not arrived from the other
        /// device yet, or a tombstone whose chain ends nowhere. The view matches nothing, so it never shows more than it
        /// asked for, and the next read that has the record shows it again.
        case missingReference
        /// Set by a newer build (`SavedViewFilter.newer`). Matches nothing; the stored string stays as it is.
        case newer
        /// `SavedViewFilter.unreadable`. Matches nothing.
        case unreadable
    }

    public var instanceID: UUID
    /// As stored; `""` shows as "Untitled view".
    public var name: String
    public var sortOrder: Int
    public var createdAt: Date
    public var content: Content

    public var id: UUID { instanceID }

    public init(instanceID: UUID, name: String, sortOrder: Int, createdAt: Date, content: Content) {
        self.instanceID = instanceID
        self.name = name
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.content = content
    }

    /// What `SavedViewOrder` reads of the view.
    public var orderEntry: SavedViewOrder.Entry {
        SavedViewOrder.Entry(instanceID: instanceID, sortOrder: sortOrder, createdAt: createdAt)
    }

    /// The view's text, when its criteria can be read and have one: the library asks the index for it.
    public var searchText: String? {
        guard case .search(let text, _) = content, !SearchTokenizer.terms(of: text).isEmpty else { return nil }
        return text
    }
}

extension SavedViewRecord.Content {
    /// What `filter` means in an archive where `resolve` gives the live `instanceID` that the tag, correspondent or
    /// type `instanceID` stands for, or `nil` when there is none. Chips that resolve to the same record count once.
    public init(_ filter: SavedViewFilter, resolve: (MetadataKind, UUID) -> UUID?) {
        switch filter {
        case .newer:
            self = .newer
        case .unreadable:
            self = .unreadable
        case .filter(let criteria):
            var tokens: [SearchToken] = []
            var isMissing = false
            func add(_ kind: MetadataKind, _ id: UUID, _ token: (UUID) -> SearchToken) {
                guard let live = resolve(kind, id) else {
                    isMissing = true
                    return
                }
                if !tokens.contains(token(live)) { tokens.append(token(live)) }
            }
            for token in criteria.tokens {
                switch token {
                case .tag(let id): add(.tag, id, SearchToken.tag)
                case .correspondent(let id): add(.correspondent, id, SearchToken.correspondent)
                case .documentType(let id): add(.documentType, id, SearchToken.documentType)
                case .inbox: if !tokens.contains(.inbox) { tokens.append(.inbox) }
                case .favorites: if !tokens.contains(.favorites) { tokens.append(.favorites) }
                }
            }
            self = isMissing ? .missingReference : .search(text: criteria.text, tokens: tokens)
        }
    }
}

/// A selected saved view with the index's answer for its text (pklnx/dokumentum-legacy#15, part 4): what the library lists for it.
public struct SavedViewListing: Sendable, Equatable {
    public var view: SavedViewRecord
    /// The index's answer for the view's text (`SavedViewRecord.searchText`); `nil` until it comes back, and for a view
    /// without text.
    public var result: SearchResult?

    public init(view: SavedViewRecord, result: SearchResult?) {
        self.view = view
        self.result = result
    }

    /// The view's documents in list order: documents that are not trashed, with every chip of the view (by its
    /// selection's rule, a tag with its subtree) and, with a text, among `result`'s matches (and the documents whose
    /// archive serial number the text names, `LibrarySearch.textMatches`). A view with a text and no
    /// result yet lists nothing, as the search field does. A view whose criteria cannot be used lists nothing.
    public func documents(_ documents: [LibraryDocument], tree: TagTree) -> [LibraryDocument] {
        guard case .search(_, let tokens) = view.content else { return [] }
        let predicates = tokens.map { $0.selection.predicateIgnoringTrash(in: tree) }
        let matches = view.searchText.map { LibrarySearch.textMatches($0, result: result, in: documents) }
        return documents.filter { document in
            guard !document.isTrashed else { return false }
            if let matches, !matches.contains(document.instanceID) { return false }
            return predicates.allSatisfy { $0(document) }
        }
        .sorted(by: LibraryDocument.listOrder)
    }
}
