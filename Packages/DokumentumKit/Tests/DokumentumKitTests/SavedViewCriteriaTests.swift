import DokumentumKit
import Foundation
import Testing

/// A saved view's criteria and the search (pklnx/dokumentum-legacy#15, part 4): "Save View…" turns the search into criteria (the list becomes a
/// chip, a view's criteria combine), the stored criteria come back as the search's chips (a missing record, a newer or
/// unreadable filter), and a selected view lists exactly what its search listed.
struct SavedViewCriteriaTests {
    private static func id(_ prefix: Int, _ number: Int) -> UUID {
        UUID(uuidString: String(format: "%08d-0000-4000-8000-%012d", prefix, number))!
    }

    // Tags: Steuer › 2024, Auto.
    static let steuer = id(1, 1)
    static let year = id(1, 2)
    static let auto = id(1, 3)
    static let tree = TagTree([
        TagRecord(instanceID: steuer, parentInstanceID: nil, name: "Steuer"),
        TagRecord(instanceID: year, parentInstanceID: steuer, name: "2024"),
        TagRecord(instanceID: auto, parentInstanceID: nil, name: "Auto"),
    ])
    static let finanzamt = LibraryDocument.Reference(instanceID: id(2, 1), name: "Finanzamt")
    static let stadtwerke = LibraryDocument.Reference(instanceID: id(2, 2), name: "Stadtwerke")
    static let bescheid = LibraryDocument.Reference(instanceID: id(3, 1), name: "Bescheid")
    static let viewID = id(4, 1)

    private static func document(
        _ number: Int, inbox: Bool = false, trashed: Bool = false, tags: Set<UUID> = [],
        correspondent: LibraryDocument.Reference? = nil, type: LibraryDocument.Reference? = nil
    ) -> LibraryDocument {
        LibraryDocument(
            instanceID: id(9, number), title: "Document \(number)",
            documentDate: Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(number) * 86_400),
            createdAt: .distantPast, isInbox: inbox,
            deletedAt: trashed ? Date(timeIntervalSinceReferenceDate: 900_000_000) : nil,
            correspondent: correspondent, documentType: type, tagIDs: tags)
    }

    static let documents = [
        document(1, inbox: true, tags: [year], correspondent: finanzamt, type: bescheid),
        document(2, tags: [steuer], correspondent: stadtwerke),
        document(3, tags: [auto], correspondent: finanzamt),
        document(4, inbox: true, correspondent: stadtwerke),
        document(5, trashed: true, tags: [year], correspondent: finanzamt, type: bescheid),
    ]

    private static func numbers(_ documents: [LibraryDocument]) -> [Int] {
        documents.map { Int($0.instanceID.uuidString.suffix(12))! }
    }

    private static func result(_ numbers: [Int]) -> SearchResult {
        SearchResult(matches: Set(numbers.map { id(9, $0) }), state: .ready)
    }

    /// The criteria read back the way the store's mapping reads them, every record live.
    private static func record(_ criteria: SavedViewCriteria) -> SavedViewRecord {
        SavedViewRecord(
            instanceID: viewID, name: "View", sortOrder: 1_024, createdAt: .distantPast,
            content: SavedViewRecord.Content(SavedViewFilter(storedValue: criteria.storedValue)) { _, id in id })
    }

    /// What a selected view lists, with `result` as the index's answer for its text.
    private static func listed(
        _ view: SavedViewRecord, _ result: SearchResult?, search: LibrarySearch = LibrarySearch()
    )
        -> [Int]
    {
        numbers(
            search.apply(
                result, to: documents, selection: .savedView(view.instanceID), tree: tree,
                view: SavedViewListing(view: view, result: result)))
    }

    // MARK: Search to criteria and back

    /// Search → criteria → stored string → chips: the view lists exactly what the search listed, in list order.
    @Test func aSavedSearchListsWhatTheSearchListed() throws {
        let matches = Self.result([1, 2, 3, 4, 5])
        for search in [
            LibrarySearch(text: "steuer", tokens: [.tag(Self.steuer)], scope: .all),
            LibrarySearch(tokens: [.correspondent(Self.finanzamt.instanceID), .documentType(Self.bescheid.instanceID)]),
            LibrarySearch(text: "x", tokens: [.inbox]),
        ] {
            let criteria = try #require(search.savedViewCriteria(in: .all))
            let view = Self.record(criteria)
            let searched = Self.numbers(
                search.apply(matches, to: Self.documents, selection: .all, tree: Self.tree))
            #expect(Self.listed(view, matches) == searched, "\(criteria.storedValue)")
            #expect(view.content == .search(text: search.hasText ? search.text : "", tokens: search.tokens))
        }
        // A tag chip includes its subtree, never a trashed document.
        let tag = Self.record(try #require(LibrarySearch(tokens: [.tag(Self.steuer)]).savedViewCriteria(in: .all)))
        #expect(Self.listed(tag, nil) == [2, 1])
    }

    /// The list searched with the scope "this list" becomes a chip, before the search's own; All Documents adds none,
    /// and so does the scope All Documents.
    @Test func theSearchedListBecomesAChip() throws {
        let search = LibrarySearch(text: " rechnung ", tokens: [.tag(Self.auto)])
        let cases: [(LibrarySelection, [SavedViewCriteria.Token])] = [
            (.inbox, [.inbox, .tag(Self.auto)]),
            (.tag(Self.steuer), [.tag(Self.steuer), .tag(Self.auto)]),
            (.tag(Self.auto), [.tag(Self.auto)]),
            (.correspondent(Self.finanzamt.instanceID), [.correspondent(Self.finanzamt.instanceID), .tag(Self.auto)]),
            (.documentType(Self.bescheid.instanceID), [.documentType(Self.bescheid.instanceID), .tag(Self.auto)]),
            (.all, [.tag(Self.auto)]),
        ]
        for (selection, tokens) in cases {
            let criteria = try #require(search.savedViewCriteria(in: selection), "\(selection)")
            #expect(criteria.tokens == tokens, "\(selection)")
            #expect(criteria.text == "rechnung", "\(selection)")
        }
        var everywhere = search
        everywhere.scope = .all
        #expect(everywhere.savedViewCriteria(in: .inbox)?.tokens == [.tag(Self.auto)])
        // A text without a term is not stored.
        #expect(LibrarySearch(text: " - ", tokens: [.inbox]).savedViewCriteria(in: .all)?.text == "")
    }

    /// Inside a saved view the criteria combine: its chips first, the search's added once, the texts joined.
    @Test func insideAViewTheCriteriaCombine() throws {
        let view = Self.record(
            try #require(SavedViewCriteria(text: "steuer", tokens: [.correspondent(Self.finanzamt.instanceID)])))
        let search = LibrarySearch(
            text: "2024", tokens: [.correspondent(Self.finanzamt.instanceID), .tag(Self.year)])
        let combined = try #require(search.savedViewCriteria(in: .savedView(Self.viewID), view: view))
        #expect(combined.text == "steuer 2024")
        #expect(combined.tokens == [.correspondent(Self.finanzamt.instanceID), .tag(Self.year)])
        // The view's own list, narrowed by the search inside it, is what the combined view lists.
        let matches = Self.result([1, 3, 5])
        #expect(Self.listed(view, matches, search: search) == [1])
        #expect(Self.listed(Self.record(combined), matches) == [1])
        // The scope All Documents leaves the view out.
        var everywhere = search
        everywhere.scope = .all
        #expect(everywhere.savedViewCriteria(in: .savedView(Self.viewID), view: view)?.text == "2024")
    }

    /// "Save View…" is disabled with the scope "this list" in the Trash or Deadlines, inside a view this build cannot
    /// use or one that is not the selected view, without a search, and over a cap.
    @Test func whatCannotBeSaved() throws {
        let search = LibrarySearch(text: "rechnung")
        #expect(search.savedViewCriteria(in: .trash) == nil)
        #expect(search.savedViewCriteria(in: .upcoming) == nil)
        var everywhere = search
        everywhere.scope = .all
        #expect(everywhere.savedViewCriteria(in: .trash) != nil)
        #expect(everywhere.savedViewCriteria(in: .upcoming) != nil)
        #expect(LibrarySearch().savedViewCriteria(in: .all) == nil)
        for content in [SavedViewRecord.Content.newer, .unreadable, .missingReference] {
            let view = SavedViewRecord(
                instanceID: Self.viewID, name: "", sortOrder: 0, createdAt: .distantPast, content: content)
            #expect(search.savedViewCriteria(in: .savedView(Self.viewID), view: view) == nil, "\(content)")
            #expect(everywhere.savedViewCriteria(in: .savedView(Self.viewID), view: view) != nil, "\(content)")
        }
        #expect(search.savedViewCriteria(in: .savedView(Self.viewID), view: nil) == nil)
        let other = Self.record(try #require(SavedViewCriteria(text: "", tokens: [.inbox])))
        #expect(search.savedViewCriteria(in: .savedView(Self.id(4, 2)), view: other) == nil)
        // Caps: 20 chips; 500 characters of text.
        let tags = (1...21).map { SearchToken.tag(Self.id(5, $0)) }
        #expect(LibrarySearch(tokens: Array(tags.prefix(20))).savedViewCriteria(in: .all) != nil)
        #expect(LibrarySearch(tokens: tags).savedViewCriteria(in: .all) == nil)
        #expect(LibrarySearch(text: String(repeating: "a", count: 500)).savedViewCriteria(in: .all) != nil)
        #expect(LibrarySearch(text: String(repeating: "a", count: 501)).savedViewCriteria(in: .all) == nil)
    }

    /// The text is capped at 2,000 UTF-8 bytes too (review B6 of pklnx/dokumentum-legacy#249): 500 clusters of an "e" with combining marks are
    /// 500 characters but far more bytes. German text reaches the character cap first.
    @Test func theTextIsCappedInBytes() {
        let stacked = String(repeating: "e" + String(repeating: "\u{0301}", count: 3), count: 286)
        #expect(stacked.count == 286)
        #expect(stacked.utf8.count == 2_002)
        #expect(SavedViewCriteria(text: stacked, tokens: []) == nil)
        let fits = String(repeating: "e" + String(repeating: "\u{0301}", count: 3), count: 285) + "e"
        #expect(fits.utf8.count == 1_996)
        #expect(SavedViewCriteria(text: fits, tokens: []) != nil)
        let german = String(repeating: "ä", count: 500)
        #expect(german.utf8.count == 1_000)
        #expect(SavedViewCriteria(text: german, tokens: []) != nil)
        #expect(SavedViewCriteria(text: german + "ä", tokens: []) == nil)
        #expect(SavedViewCriteria.maxTextUTF8Bytes == 2_000)
    }

    // MARK: Stored criteria to chips

    /// A chip whose record is gone (or of another kind) makes the view match nothing and say so; a Favorites chip is the
    /// search's Favorites chip since pklnx/dokumentum-legacy#14's part 3 (it read as set by a newer version before); chips that resolve to one
    /// record count once.
    @Test func storedChipsResolveOrMatchNothing() throws {
        let criteria = try #require(
            SavedViewCriteria(
                text: "a", tokens: [.tag(Self.steuer), .correspondent(Self.finanzamt.instanceID), .tag(Self.auto)]))
        let filter = SavedViewFilter.filter(criteria)
        // Steuer merged into Auto: both chips are Auto.
        let merged = SavedViewRecord.Content(filter) { kind, id in kind == .tag && id == Self.steuer ? Self.auto : id }
        #expect(merged == .search(text: "a", tokens: [.tag(Self.auto), .correspondent(Self.finanzamt.instanceID)]))
        let gone = SavedViewRecord.Content(filter) { _, id in id == Self.finanzamt.instanceID ? nil : id }
        #expect(gone == .missingReference)
        let favorites = try #require(SavedViewCriteria(text: "", tokens: [.inbox, .favorites, .favorites]))
        let read = SavedViewRecord.Content(.filter(favorites)) { _, id in id }
        #expect(read == .search(text: "", tokens: [.inbox, .favorites]))
        #expect(SavedViewRecord.Content(.newer) { _, id in id } == .newer)
        #expect(SavedViewRecord.Content(.unreadable) { _, id in id } == .unreadable)

        // None of them lists a document, whatever the index answers.
        for content in [SavedViewRecord.Content.missingReference, .newer, .unreadable] {
            let view = SavedViewRecord(
                instanceID: Self.viewID, name: "", sortOrder: 0, createdAt: .distantPast, content: content)
            #expect(Self.listed(view, Self.result([1, 2, 3, 4, 5])).isEmpty, "\(content)")
            // The search inside it finds nothing either, with the scope "this list".
            #expect(Self.listed(view, nil, search: LibrarySearch(tokens: [.inbox])).isEmpty, "\(content)")
        }
    }

    /// A view with a text lists nothing until the index answers, and then only the answer's matches; a view without
    /// text needs no answer. The selection itself matches nothing and counts nothing.
    @Test func aViewWithTextWaitsForItsResult() throws {
        let view = Self.record(try #require(SavedViewCriteria(text: "steuer", tokens: [])))
        #expect(view.searchText == "steuer")
        #expect(Self.listed(view, nil).isEmpty)
        #expect(Self.listed(view, Self.result([2, 5])) == [2])
        let chipsOnly = Self.record(try #require(SavedViewCriteria(text: " - ", tokens: [.inbox])))
        #expect(chipsOnly.searchText == nil)
        #expect(Self.listed(chipsOnly, nil) == [4, 1])
        // Without the listing, or with another view's, the selection lists nothing.
        let selection = LibrarySelection.savedView(Self.viewID)
        #expect(LibrarySearch().apply(nil, to: Self.documents, selection: selection, tree: Self.tree).isEmpty)
        #expect(selection.filter(Self.documents, in: Self.tree).isEmpty)
        #expect(LibraryCounts(Self.documents, tree: Self.tree).count(for: selection) == 0)
    }
}
