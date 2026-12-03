import DokumentumKit
import Foundation
import Testing

/// A document's notes in the search (pklnx/dokumentum-legacy#14, part 2; plan §7): the note's words are metadata, found the way a title's words
/// are (prefix, infix from 4 characters, ä/ae), and an edit of the note replaces its words.
struct SearchFieldsNotesTests {
    static func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000243-0000-4000-8000-%012d", number))!
    }

    private static func index(_ notes: [Int: String]) -> SearchIndex {
        var index = SearchIndex()
        for (number, note) in notes.sorted(by: { $0.key < $1.key }) {
            index.setMetadata(SearchFields(title: "Dokument \(number)", notes: note), for: id(number))
        }
        index.mergeOverflow()
        return index
    }

    private func numbers(_ ids: Set<UUID>) -> [Int] {
        ids.map { Int($0.uuidString.suffix(12))! }.sorted()
    }

    @Test func aWordOfTheNoteFindsTheDocument() {
        let index = Self.index([
            1: "**Schadenfreiheitsklasse** SF 12, [Portal](https://example.com/vertrag)",
            2: "Termin beim Zahnarzt",
            3: "",
        ])
        #expect(numbers(index.search("schadenfreiheitsklasse")) == [1])
        #expect(numbers(index.search("zahnarzt")) == [2])
        // Prefix, and infix from 4 characters.
        #expect(numbers(index.search("schaden")) == [1])
        #expect(numbers(index.search("freiheit")) == [1])
        #expect(numbers(index.search("arzt")) == [2])
        #expect(numbers(index.search("arz")) == [])
    }

    @Test func aTranscriptionFindsAnUmlautInTheNote() {
        let index = Self.index([1: "Rückruf von Frau Müller", 2: "Rückruf von Frau Schmidt"])
        #expect(numbers(index.search("Mueller")) == [1])
        #expect(numbers(index.search("rueckruf")) == [1, 2])
    }

    /// A changed note drops its old words; a cleared note drops all of them, and the title still finds the document.
    @Test func anEditedNoteDropsItsOldWords() {
        var index = Self.index([1: "Garantie bis März"])
        #expect(numbers(index.search("garantie")) == [1])
        let changed = index.setMetadata(SearchFields(title: "Dokument 1", notes: "Rechnung bezahlt"), for: Self.id(1))
        #expect(changed)
        #expect(numbers(index.search("garantie")) == [])
        #expect(numbers(index.search("bezahlt")) == [1])
        let cleared = index.setMetadata(SearchFields(title: "Dokument 1"), for: Self.id(1))
        #expect(cleared)
        #expect(numbers(index.search("bezahlt")) == [])
        #expect(numbers(index.search("dokument")) == [1])
    }

    /// Equal fields, the note included, are not tokenised again; a note that differs is.
    @Test func anEqualNoteIsNotTokenisedAgain() {
        var index = Self.index([1: "Garantie bis März"])
        let equal = index.setMetadata(SearchFields(title: "Dokument 1", notes: "Garantie bis März"), for: Self.id(1))
        #expect(!equal)
        let other = index.setMetadata(SearchFields(title: "Dokument 1", notes: "Garantie bis April"), for: Self.id(1))
        #expect(other)
    }

    /// The library row's note reaches the fields.
    @Test func theRowsNoteIsInTheFields() {
        let row = LibraryDocument(
            instanceID: Self.id(1), title: "Dokument", documentDate: Date(timeIntervalSinceReferenceDate: 0),
            createdAt: Date(timeIntervalSinceReferenceDate: 0), isInbox: true, notes: "Garantie")
        #expect(SearchFields(row, tree: TagTree([])).notes == "Garantie")
    }
}
