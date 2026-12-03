import DokumentumKit
import Foundation
import Testing

/// Favorites (pklnx/dokumentum-legacy#14, part 3; plan §4, maintainer decision Q5): the sidebar's Favorites row lists and counts the favorites
/// that are not trashed, the search's Favorites chip filters by the flag (trashed favorites only in the Trash), it is
/// suggested like the Inbox chip but never in the Trash, and a search in Favorites saves as a view with that chip.
struct FavoritesSelectionTests {
    private static func id(_ prefix: Int, _ number: Int) -> UUID {
        UUID(uuidString: String(format: "%08d-0000-4000-8000-%012d", prefix, number))!
    }

    static let tax = id(1, 1)
    static let tags = [TagRecord(instanceID: tax, parentInstanceID: nil, name: "Steuer")]
    static let tree = TagTree(tags)

    private static func document(
        _ number: Int, favorite: Bool = false, inbox: Bool = false, trashed: Bool = false, tags: Set<UUID> = []
    ) -> LibraryDocument {
        LibraryDocument(
            instanceID: id(9, number), title: "Document \(number)",
            documentDate: Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(number) * 86_400),
            createdAt: .distantPast, isInbox: inbox,
            deletedAt: trashed ? Date(timeIntervalSinceReferenceDate: 900_000_000) : nil, tagIDs: tags,
            isFavorite: favorite)
    }

    static let documents = [
        document(1, favorite: true, inbox: true, tags: [tax]),
        document(2),
        document(3, favorite: true),
        document(4, inbox: true, tags: [tax]),
        document(5, favorite: true, trashed: true, tags: [tax]),
        document(6, trashed: true),
    ]
    static let snapshot = LibrarySnapshot(documents: documents, tags: tags)

    private static func numbers(_ documents: [LibraryDocument]) -> [Int] {
        documents.map { Int($0.instanceID.uuidString.suffix(12))! }
    }

    private static func suggestions(
        _ text: String, tokens: [SearchToken] = [], scope: SearchScope = .selection, in selection: LibrarySelection
    ) -> [SearchToken] {
        LibrarySearch(text: text, tokens: tokens, scope: scope).suggestions(
            in: snapshot, tree: tree, selection: selection, inboxName: "Posteingang", favoritesName: "Favoriten")
    }

    @Test func theFavoritesRowListsAndCountsFavoritesThatAreNotTrashed() {
        #expect(Self.numbers(LibrarySelection.favorites.filter(Self.documents, in: Self.tree)) == [3, 1])
        let counts = LibraryCounts(Self.documents, tree: Self.tree)
        #expect(counts.count(for: .favorites) == 2)
        #expect(counts.favorites == 2)
        #expect(counts.count(for: .trash) == 2)
        // A trashed favorite keeps its flag and is in the Trash only.
        #expect(Self.numbers(LibrarySelection.trash.filter(Self.documents, in: Self.tree)) == [6, 5])
        #expect(LibrarySelection.favorites.matchesIgnoringTrash(Self.documents[4], in: Self.tree))
        #expect(!LibrarySelection.favorites.matches(Self.documents[4], in: Self.tree))
    }

    /// The chip narrows any list to favorites; the scope alone decides trashed or not, so in the Trash it finds the
    /// trashed favorite.
    @Test func theFavoritesChipFiltersByTheFlag() {
        let search = LibrarySearch(tokens: [.favorites])
        #expect(search.isActive)
        #expect(Self.numbers(search.apply(nil, to: Self.documents, selection: .all, tree: Self.tree)) == [3, 1])
        #expect(Self.numbers(search.apply(nil, to: Self.documents, selection: .inbox, tree: Self.tree)) == [1])
        #expect(Self.numbers(search.apply(nil, to: Self.documents, selection: .trash, tree: Self.tree)) == [5])
        let withTag = LibrarySearch(tokens: [.favorites, .tag(Self.tax)])
        #expect(Self.numbers(withTag.apply(nil, to: Self.documents, selection: .all, tree: Self.tree)) == [1])
        #expect(SearchToken.favorites.selection == .favorites)
    }

    /// Offered like the Inbox chip, when a word of its localized name starts with the text; not when chosen already and
    /// not while the search looks in the Trash.
    @Test func theChipIsSuggestedButNotInTheTrash() {
        #expect(Self.suggestions("fav", in: .all) == [.favorites])
        #expect(Self.suggestions("FAVORITEN", in: .inbox) == [.favorites])
        #expect(Self.suggestions("orit", in: .all) == [])
        #expect(Self.suggestions("fav", tokens: [.favorites], in: .all) == [])
        #expect(Self.suggestions("fav", in: .trash) == [])
        // The scope All Documents looks outside the Trash, so the chip is offered there.
        #expect(Self.suggestions("fav", scope: .all, in: .trash) == [.favorites])
    }

    /// "Save View…" in Favorites with the scope "this list" stores the Favorites chip; read back, the view lists what the
    /// search listed (pklnx/dokumentum-legacy#15, Q6: a Favorites chip, usable from this part on).
    @Test func aSearchInFavoritesSavesAViewWithTheFavoritesChip() throws {
        let search = LibrarySearch(tokens: [.tag(Self.tax)])
        let criteria = try #require(search.savedViewCriteria(in: .favorites))
        #expect(criteria.tokens == [.favorites, .tag(Self.tax)])
        #expect(LibrarySearch(text: "x", scope: .all).savedViewCriteria(in: .favorites)?.tokens == [])
        let viewID = Self.id(4, 1)
        let view = SavedViewRecord(
            instanceID: viewID, name: "Steuer", sortOrder: 1_024, createdAt: .distantPast,
            content: SavedViewRecord.Content(SavedViewFilter(storedValue: criteria.storedValue)) { _, id in id })
        #expect(view.content == .search(text: "", tokens: [.favorites, .tag(Self.tax)]))
        let listed = LibrarySearch().apply(
            nil, to: Self.documents, selection: .savedView(viewID), tree: Self.tree,
            view: SavedViewListing(view: view, result: nil))
        let searched = search.apply(nil, to: Self.documents, selection: .favorites, tree: Self.tree)
        #expect(Self.numbers(listed) == [1])
        #expect(listed == searched)
        #expect(SearchToken.favorites.savedViewToken == .favorites)
    }

    /// VoiceOver adds "favorite" to the row's sentence.
    @Test func theRowSentenceSaysFavorite() {
        let strings = LibraryDocument.AccessibilityStrings(
            date: { _ in "9 May" }, tags: { "tags: \($0.joined(separator: " and "))" }, inInbox: "in inbox",
            favorite: "favorite")
        func label(_ index: Int) -> String {
            Self.documents[index].accessibilityLabel(displayTitle: "Doc", tagPaths: [], strings: strings)
        }
        #expect(label(2) == "Doc, 9 May, favorite")
        #expect(label(1) == "Doc, 9 May")
        #expect(
            Self.documents[0].accessibilityLabel(displayTitle: "Doc", tagPaths: ["Steuer"], strings: strings)
                == "Doc, 9 May, tags: Steuer, in inbox, favorite")
    }
}
