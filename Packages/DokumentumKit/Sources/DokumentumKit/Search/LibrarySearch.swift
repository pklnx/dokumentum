import Foundation

/// A filter chip of the search field (plan of pklnx/dokumentum-legacy#7, P3).
public enum SearchToken: Sendable, Hashable, Identifiable {
    /// The tag and every tag below it.
    case tag(UUID)
    case correspondent(UUID)
    case documentType(UUID)
    case inbox
    /// The favorites (pklnx/dokumentum-legacy#14, part 3; maintainer decision Q5).
    case favorites

    /// Itself: a chip of the search field is identified by what it filters (`.searchable` needs `Identifiable`).
    public var id: Self { self }

    /// The sidebar selection with the same rule.
    public var selection: LibrarySelection {
        switch self {
        case .tag(let id): .tag(id)
        case .correspondent(let id): .correspondent(id)
        case .documentType(let id): .documentType(id)
        case .inbox: .inbox
        case .favorites: .favorites
        }
    }
}

/// Where the search looks (plan of pklnx/dokumentum-legacy#7, P2).
public enum SearchScope: Sendable, Hashable {
    /// The list selected in the sidebar.
    case selection
    /// All documents that are not trashed.
    case all
}

/// What the search field holds, and how it turns the index's matches into the list's rows (plan of pklnx/dokumentum-legacy#7,
/// Approach 4).
public struct LibrarySearch: Sendable, Hashable {
    public var text: String
    public var tokens: [SearchToken]
    public var scope: SearchScope

    /// The most suggestions offered at once.
    public static let suggestionLimit = 8

    public init(text: String = "", tokens: [SearchToken] = [], scope: SearchScope = .selection) {
        self.text = text
        self.tokens = tokens
        self.scope = scope
    }

    /// Whether the text has a term. A text of spaces and punctuation only has none.
    public var hasText: Bool { !SearchTokenizer.terms(of: text).isEmpty }

    /// No text and no tokens is no search.
    public var isActive: Bool { hasText || !tokens.isEmpty }

    /// The selection the search looks in: the sidebar's, or All Documents.
    public func scopeSelection(for selection: LibrarySelection) -> LibrarySelection {
        scope == .all ? .all : selection
    }

    /// The rows to list, in list order.
    /// - The scope alone decides trashed or not (Revision 1, B2): the Trash keeps only trashed documents, every
    ///   other scope only documents that are not trashed.
    /// - Each token must hold, with its selection's rule but without the trash guard
    ///   (`LibrarySelection.matchesIgnoringTrash`).
    /// - With a text, only `result`'s matches stay; with a text and no result yet, nothing does. A text that is an
    ///   archive serial number ("0042", "ASN 42") matches by the number too, with or without a result, and with its
    ///   prefix by the number only (`textMatches`; pklnx/dokumentum-legacy#14, part 3).
    /// - Not active: the selection's own list.
    /// - A saved view (pklnx/dokumentum-legacy#15, part 4) as the list: `view`'s documents (`SavedViewListing`), which the search then narrows
    ///   with the scope "this list"; the scope All Documents searches All Documents as everywhere. Without `view` a
    ///   saved view lists nothing.
    public func apply(
        _ result: SearchResult?, to documents: [LibraryDocument], selection: LibrarySelection, tree: TagTree,
        view: SavedViewListing? = nil
    ) -> [LibraryDocument] {
        let list = isActive ? scopeSelection(for: selection) : selection
        let scoped: [LibraryDocument]
        if case .savedView(let id) = list {
            scoped = view.map { $0.view.instanceID == id ? $0.documents(documents, tree: tree) : [] } ?? []
        } else {
            scoped = list.filter(documents, in: tree)
        }
        guard isActive else { return scoped }
        let predicates = tokens.map { $0.selection.predicateIgnoringTrash(in: tree) }
        let matches: Set<UUID>? = hasText ? Self.textMatches(text, result: result, in: scoped) : nil
        return scoped.filter { document in
            if let matches, !matches.contains(document.instanceID) { return false }
            return predicates.allSatisfy { $0(document) }
        }
    }

    /// The documents among `documents` that a search text matches (pklnx/dokumentum-legacy#14, part 3). The search field, a saved view's text
    /// and Find Documents all go through it.
    /// - A text that is only an archive serial number with its prefix ("ASN 42", "asn0042"; `SerialNumber(query:)`)
    ///   matches the documents with that number and nothing else. The index alone would also match every numbered
    ///   document with a word that starts with the digits ("ASN 2" and a "2024" in the text).
    /// - A text that is only digits ("42", "0042") matches the index's matches and the documents with that number: the
    ///   digits can mean the number or a word of the text. The index finds "42" by the number's forms in
    ///   `SearchFields`, "0042" only this way.
    /// - Any other text matches the index's matches (`result`; none without one).
    public static func textMatches(_ text: String, result: SearchResult?, in documents: [LibraryDocument]) -> Set<UUID>
    {
        guard let number = SerialNumber(query: text) else { return result?.matches ?? [] }
        let numbered = Set(documents.filter { $0.serialNumber == number }.map(\.instanceID))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPrefixed = trimmed.uppercased().hasPrefix(SerialNumber.prefix)
        return isPrefixed ? numbered : numbered.union(result?.matches ?? [])
    }

    /// The tokens offered for the text typed: tags (by display path), correspondents, types, the Inbox and the
    /// Favorites, whose name has a word that starts with each term of the text; tags first, each kind by name, at most
    /// `suggestionLimit`. Tokens already chosen are not offered, nor the Inbox and the Favorites when the search looks
    /// in the Trash (P3; pklnx/dokumentum-legacy#14, part 3). No text, no suggestions.
    /// - Parameters:
    ///   - inboxName: the Inbox's name as the app shows it (Kit has no strings of its own).
    ///   - favoritesName: the Favorites' name as the app shows it.
    public func suggestions(
        in snapshot: LibrarySnapshot, tree: TagTree, selection: LibrarySelection, inboxName: String,
        favoritesName: String
    ) -> [SearchToken] {
        let terms = SearchTokenizer.terms(of: text)
        guard !terms.isEmpty else { return [] }
        var cache = SearchNormalizer.Cache()
        func matches(_ name: String) -> Bool {
            let words = SearchTokenizer.words(of: name, cache: &cache)
            return terms.allSatisfy { term in
                term.forms.contains { form in words.contains { $0.hasPrefix(form) } }
            }
        }
        func byName(_ items: [(SearchToken, String, UUID)]) -> [SearchToken] {
            items.sorted { lhs, rhs in
                switch lhs.1.localizedStandardCompare(rhs.1) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: return lhs.2.uuidString < rhs.2.uuidString
                }
            }.map(\.0)
        }
        let chosen = Set(tokens)
        var result: [SearchToken] = []
        let tags = snapshot.tags.map {
            (SearchToken.tag($0.instanceID), tree.displayPath(of: $0.instanceID), $0.instanceID)
        }
        result += byName(tags.filter { !chosen.contains($0.0) && matches($0.1) })
        result += byName(
            snapshot.correspondents.map { (SearchToken.correspondent($0.instanceID), $0.name, $0.instanceID) }
                .filter { !chosen.contains($0.0) && matches($0.1) })
        result += byName(
            snapshot.documentTypes.map { (SearchToken.documentType($0.instanceID), $0.name, $0.instanceID) }
                .filter { !chosen.contains($0.0) && matches($0.1) })
        let inTrash = scopeSelection(for: selection) == .trash
        if !inTrash, !chosen.contains(.inbox), matches(inboxName) {
            result.append(.inbox)
        }
        if !inTrash, !chosen.contains(.favorites), matches(favoritesName) {
            result.append(.favorites)
        }
        return Array(result.prefix(Self.suggestionLimit))
    }
}

// MARK: Saved views (pklnx/dokumentum-legacy#15, part 4)

extension SearchToken {
    /// The chip as a saved view stores it.
    public var savedViewToken: SavedViewCriteria.Token {
        switch self {
        case .tag(let id): .tag(id)
        case .correspondent(let id): .correspondent(id)
        case .documentType(let id): .documentType(id)
        case .inbox: .inbox
        case .favorites: .favorites
        }
    }
}

extension LibrarySearch {
    /// The criteria "Save View…" stores for this search in `selection` (pklnx/dokumentum-legacy#15, Q6), or `nil` when it cannot be saved:
    /// - no search (no text, no chip);
    /// - the scope "this list" in the Trash or Deadlines, which no view can hold (a view never looks in the Trash);
    /// - the scope "this list" in a saved view whose criteria this build cannot use (`view` is that view; a newer,
    ///   unreadable or missing one), or in a view `view` is not;
    /// - over a cap of `SavedViewCriteria` (20 chips, 500 characters or 2,000 bytes of text).
    ///
    /// **The list becomes a chip:** with the scope "this list", the Inbox, the Favorites (pklnx/dokumentum-legacy#14, part 3), a tag, a
    /// correspondent or a type is stored as its chip, before the search's own. Inside a saved view its criteria are combined with the search's: its chips
    /// come first, the search's are added, and the texts are joined with a space (the terms are ANDed anyway). The scope
    /// All Documents stores the search alone. A chip already there counts once. A text without a term is not stored.
    public func savedViewCriteria(in selection: LibrarySelection, view: SavedViewRecord? = nil) -> SavedViewCriteria? {
        guard isActive else { return nil }
        var tokens: [SearchToken] = []
        var texts: [String] = []
        switch scopeSelection(for: selection) {
        case .all: break
        case .inbox: tokens.append(.inbox)
        case .favorites: tokens.append(.favorites)
        case .tag(let id): tokens.append(.tag(id))
        case .correspondent(let id): tokens.append(.correspondent(id))
        case .documentType(let id): tokens.append(.documentType(id))
        case .trash, .upcoming: return nil
        case .savedView(let id):
            guard let view, view.instanceID == id, case .search(let text, let viewTokens) = view.content else {
                return nil
            }
            tokens += viewTokens
            texts.append(text)
        }
        for token in self.tokens where !tokens.contains(token) { tokens.append(token) }
        if hasText { texts.append(text) }
        let joined = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .joined(separator: " ")
        return SavedViewCriteria(text: joined, tokens: tokens.map(\.savedViewToken))
    }
}
