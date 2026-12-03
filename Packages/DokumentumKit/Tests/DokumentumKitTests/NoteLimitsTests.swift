import DokumentumKit
import Testing

/// `NoteLimits` (pklnx/dokumentum-legacy#14, part 1; Revision 1 R1.3 with the coordinator's RN1; lowered by gate G1 in part 2, pklnx/dokumentum-legacy#243): a note
/// fits only within both caps, 2,000 characters (`String.count`) and 8,000 UTF-8 bytes.
struct NoteLimitsTests {
    @Test func theCapsAreTwoThousandCharactersAndEightThousandBytes() {
        #expect(NoteLimits.characters == 2_000)
        #expect(NoteLimits.utf8Bytes == 8_000)
        #expect(NoteLimits.counterThreshold == 1_800)
    }

    /// ASCII text reaches the character cap first: 2,000 characters fit, 2,001 do not.
    @Test func asciiTextIsCappedByCharacters() {
        let atCap = String(repeating: "a", count: 2_000)
        #expect(NoteLimits.check(atCap) == .fits)
        #expect(NoteLimits.fits(atCap))
        #expect(NoteLimits.check(atCap + "a") == .tooManyCharacters)
        #expect(NoteLimits.check("") == .fits)
    }

    /// Two- and three-byte text (German, CJK) reaches the character cap first: 2,000 "ä" (4,000 bytes) and 2,000 "日"
    /// (6,000 bytes) fit, one more does not.
    @Test func twoAndThreeByteTextIsCappedByCharacters() {
        for character in ["ä", "日"] {
            let atCap = String(repeating: character, count: 2_000)
            #expect(atCap.utf8.count < NoteLimits.utf8Bytes)
            #expect(NoteLimits.check(atCap) == .fits)
            #expect(NoteLimits.check(atCap + character) == .tooManyCharacters)
        }
    }

    /// Four-byte emoji reach both caps together: 2,000 are 8,000 bytes and fit; one more exceeds both and reads as too
    /// many characters.
    @Test func fourByteTextReachesBothCapsTogether() {
        let atCap = String(repeating: "\u{1F600}", count: 2_000)
        #expect(atCap.count == 2_000 && atCap.utf8.count == 8_000)
        #expect(NoteLimits.check(atCap) == .fits)
        #expect(NoteLimits.check(atCap + "\u{1F600}") == .tooManyCharacters)
    }

    /// One grapheme cluster can hold any number of combining scalars: 1,000 clusters of "e" with 40 combining acute
    /// accents each are 1,000 characters and 81,000 bytes, so they fail on bytes only. 400 clusters with 9 accents each
    /// (7,600 bytes) fit, 500 (9,500 bytes) do not.
    @Test func combiningMarksAreCappedByBytes() {
        let cluster = "e" + String(repeating: "\u{0301}", count: 40)
        let note = String(repeating: cluster, count: 1_000)
        #expect(note.count == 1_000 && note.utf8.count == 81_000)
        #expect(NoteLimits.check(note) == .tooManyBytes)
        #expect(!NoteLimits.fits(note))
        let short = "e" + String(repeating: "\u{0301}", count: 9)
        #expect(NoteLimits.check(String(repeating: short, count: 400)) == .fits)
        #expect(NoteLimits.check(String(repeating: short, count: 500)) == .tooManyBytes)
    }

    /// The stored form (pklnx/dokumentum-legacy#14, part 2): only trailing whitespace and newlines are cut, leading and inner ones stay, and a
    /// blank note is empty.
    @Test func theStoredNoteCutsOnlyTrailingWhitespace() {
        #expect(NoteLimits.stored("  Zeile 1\n\n Zeile 2 \t\n \n") == "  Zeile 1\n\n Zeile 2")
        #expect(NoteLimits.stored("**fett**") == "**fett**")
        #expect(NoteLimits.stored(" \n\t\u{00A0}\u{2028}") == "")
        #expect(NoteLimits.stored("") == "")
    }
}
