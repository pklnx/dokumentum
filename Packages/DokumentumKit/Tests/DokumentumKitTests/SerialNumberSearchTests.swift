import DokumentumKit
import Foundation
import Testing

/// Searching by the archive serial number (pklnx/dokumentum-legacy#14, part 3; plan §7): the index finds "42", "ASN 42" and "asn42" through the
/// number's forms in `SearchFields`, and `LibrarySearch` adds the documents whose number a text like "0042" names; a
/// text with the "ASN" prefix matches by the number only. "4 2" and "420" do not find ASN 42. The search field, a saved
/// view's text and Find Documents share this path.
struct SerialNumberSearchTests {
    private static func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000244-0001-4000-8000-%012d", number))!
    }

    private static func document(_ number: Int, _ title: String, asn: Int?, trashed: Bool = false) -> LibraryDocument {
        LibraryDocument(
            instanceID: id(number), title: title,
            documentDate: Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(number) * 86_400),
            createdAt: .distantPast, isInbox: false,
            deletedAt: trashed ? Date(timeIntervalSinceReferenceDate: 900_000_000) : nil,
            serialNumber: asn.flatMap { SerialNumber($0) })
    }

    static let documents = [
        document(1, "Stromrechnung", asn: 42), document(2, "Steuerbescheid 2024", asn: 7),
        document(3, "Mietvertrag", asn: nil), document(4, "Kfz-Versicherung", asn: 4_200),
        document(5, "Wasserrechnung", asn: 2, trashed: true),
    ]
    static let tree = TagTree([])

    static let index: SearchIndex = {
        var index = SearchIndex()
        for document in documents { index.setMetadata(SearchFields(document, tree: tree), for: document.instanceID) }
        index.mergeOverflow()
        return index
    }()

    private static func numbers(_ documents: [LibraryDocument]) -> [Int] {
        documents.map { Int($0.instanceID.uuidString.suffix(12))! }.sorted()
    }

    /// The search field's path: the index's answer for the text, then `LibrarySearch.apply`.
    private static func found(_ text: String, in selection: LibrarySelection = .all) -> [Int] {
        let search = LibrarySearch(text: text)
        let result = SearchResult(matches: index.search(text), state: .ready)
        return numbers(search.apply(result, to: documents, selection: selection, tree: tree))
    }

    @Test func theNumbersFormsFindTheDocument() {
        for text in ["0042", "000042", "ASN 42", "asn42", "ASN42", "asn 0042", " ASN 42 "] {
            #expect(Self.found(text) == [1], "\(text)")
        }
        // Digits alone are also a word's start, as everywhere in the search: "42" finds ASN 4200 too.
        #expect(Self.found("42") == [1, 4])
        #expect(Self.found("7") == [2])
        #expect(Self.found("ASN 0007") == [2])
    }

    /// "4 2" is two words, no number; "420" is the start of ASN 4200, not ASN 42.
    @Test func otherNumbersDoNotFindIt() {
        #expect(Self.found("4 2") == [])
        #expect(Self.found("420") == [4])
        #expect(Self.found("43") == [])
        #expect(Self.found("ASN 43") == [])
    }

    /// With its prefix the text names a number and nothing else: "ASN 2" does not find the numbered tax notice by the
    /// "2024" in its title. Digits alone still find words: "2" finds it.
    @Test func thePrefixMatchesByTheNumberOnly() {
        #expect(Self.index.search("ASN 2") == [Self.id(2), Self.id(5)])
        #expect(Self.found("ASN 2") == [])
        #expect(Self.found("asn 7") == [2])
        #expect(Self.found("2") == [2])
        #expect(Self.found("2024") == [2])
    }

    /// The number's forms are metadata, so "0042" also finds a document before the index has answered; the scope still
    /// decides trashed or not.
    @Test func theNumberQueryNeedsNoIndexAnswerAndKeepsTheScope() {
        let unanswered = LibrarySearch(text: "0042").apply(nil, to: Self.documents, selection: .all, tree: Self.tree)
        #expect(Self.numbers(unanswered) == [1])
        #expect(Self.found("ASN 2") == [])
        #expect(Self.found("ASN 2", in: .trash) == [5])
        #expect(LibrarySearch.textMatches("Stromrechnung", result: nil, in: Self.documents).isEmpty)
    }

    /// An edited number replaces its forms in the index; a cleared one drops them.
    @Test func anEditedNumberReplacesItsForms() throws {
        var index = SearchIndex()
        index.setMetadata(SearchFields(Self.documents[0], tree: Self.tree), for: Self.id(1))
        #expect(index.search("asn42") == [Self.id(1)])
        let edited = LibraryDocument(
            instanceID: Self.id(1), title: "Stromrechnung", documentDate: .distantPast, createdAt: .distantPast,
            isInbox: false, serialNumber: SerialNumber(43))
        let changed = index.setMetadata(SearchFields(edited, tree: Self.tree), for: Self.id(1))
        #expect(changed)
        #expect(index.search("asn42").isEmpty)
        #expect(index.search("asn43") == [Self.id(1)])
        var cleared = edited
        cleared.serialNumber = nil
        let cleared1 = index.setMetadata(SearchFields(cleared, tree: Self.tree), for: Self.id(1))
        #expect(cleared1)
        #expect(index.search("asn43").isEmpty)
        // The same fields again are no change: nothing is tokenised again.
        let again = index.setMetadata(SearchFields(cleared, tree: Self.tree), for: Self.id(1))
        #expect(!again)
    }

    /// A saved view's text goes through the same matching.
    @Test func aSavedViewsTextFindsByTheNumber() throws {
        let criteria = try #require(SavedViewCriteria(text: "0042", tokens: []))
        let viewID = Self.id(99)
        let view = SavedViewRecord(
            instanceID: viewID, name: "", sortOrder: 0, createdAt: .distantPast,
            content: SavedViewRecord.Content(.filter(criteria)) { _, id in id })
        let result = SearchResult(matches: Self.index.search("0042"), state: .ready)
        let listed = SavedViewListing(view: view, result: result).documents(Self.documents, tree: Self.tree)
        #expect(Self.numbers(listed) == [1])
    }
}
