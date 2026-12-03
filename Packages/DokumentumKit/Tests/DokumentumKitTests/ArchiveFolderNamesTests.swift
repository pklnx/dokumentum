import DokumentumKit
import Foundation
import Testing

/// `ArchiveFolderNames` (pklnx/dokumentum-legacy#17, part 1; plan §1, N5): `<date> <title> (<8 hex>)`, the title made safe for every file
/// system, cut by bytes at grapheme boundaries, clashes detected case- and normalization-insensitively.
struct ArchiveFolderNamesTests {
    static let utc = TimeZone(identifier: "UTC")!
    /// 2026-11-16 10:00 UTC.
    static let day = Date(timeIntervalSince1970: 1_794_823_200)
    static let instanceID = UUID(uuidString: "3F2A9C01-1111-2222-3333-444455556666")!

    static func name(
        _ title: String, originalFileName: String = "", instanceID: UUID = instanceID, date: Date = day,
        timeZone: TimeZone = utc
    ) -> String {
        var taken: Set<String> = []
        return ArchiveFolderNames.name(
            documentDate: date, title: title, originalFileName: originalFileName, instanceID: instanceID,
            timeZone: timeZone, taken: &taken)
    }

    /// Checks what every name must hold: within 255 bytes in both normal forms, none of the replaced characters, no
    /// control character, no leading dot.
    static func expectSafe(_ name: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(name.utf8.count <= 255, sourceLocation: sourceLocation)
        #expect(name.decomposedStringWithCanonicalMapping.utf8.count <= 255, sourceLocation: sourceLocation)
        // Bytes, not `==`: Swift compares strings by canonical equivalence.
        #expect(
            Array(name.utf8) == Array(name.precomposedStringWithCanonicalMapping.utf8), sourceLocation: sourceLocation)
        #expect(!name.contains { ArchiveFolderNames.replacedCharacters.contains($0) }, sourceLocation: sourceLocation)
        #expect(
            !name.unicodeScalars.contains { $0.properties.generalCategory == .control }, sourceLocation: sourceLocation)
        #expect(!name.hasPrefix("."), sourceLocation: sourceLocation)
    }

    @Test func theNameIsTheDateTheTitleAndEightHexOfTheInstanceID() {
        let name = Self.name("Stromrechnung")
        #expect(name == "2026-11-16 Stromrechnung (3f2a9c01)")
        Self.expectSafe(name)
    }

    @Test func aSlashAColonAndTheOtherReservedCharactersAreReplaced() {
        let name = Self.name(#"Rechnung 01/2026: Strom \ * ? " < > |"#)
        #expect(name == "2026-11-16 Rechnung 01_2026_ Strom _ _ _ _ _ _ _ (3f2a9c01)")
        Self.expectSafe(name)
    }

    @Test func controlCharactersAreReplaced() {
        let name = Self.name("Line\nBreak\u{0}Tab\tEnd")
        #expect(name == "2026-11-16 Line_Break_Tab_End (3f2a9c01)")
        Self.expectSafe(name)
    }

    @Test func aLeadingDotAndTrailingDotsAreReplaced() {
        #expect(Self.name(".hidden") == "2026-11-16 _hidden (3f2a9c01)")
        #expect(Self.name("Ende...") == "2026-11-16 Ende___ (3f2a9c01)")
        #expect(Self.name("...") == "2026-11-16 ___ (3f2a9c01)")
    }

    /// Trailing spaces go with the whitespace around the title (the app shows it trimmed); a cut that ends at a space
    /// replaces it.
    @Test func trailingSpacesAreTrimmedAndACutBeforeASpaceReplacesIt() {
        #expect(Self.name("Titel   ") == "2026-11-16 Titel (3f2a9c01)")
        #expect(Self.name("  Titel") == "2026-11-16 Titel (3f2a9c01)")
        // The title's budget is 255 - "2026-11-16 " (11) - " (3f2a9c01)" (11) = 233 bytes.
        let name = Self.name(String(repeating: "x", count: 232) + "  yyyy")
        #expect(name == "2026-11-16 " + String(repeating: "x", count: 232) + "_ (3f2a9c01)")
        #expect(name.utf8.count == 255)
        Self.expectSafe(name)
    }

    @Test func twoHundredEmojiAreCutAtACharacterWithin255Bytes() throws {
        let name = Self.name(String(repeating: "😀", count: 200))
        // 233 bytes leave room for 58 four-byte emoji.
        #expect(name == "2026-11-16 " + String(repeating: "😀", count: 58) + " (3f2a9c01)")
        Self.expectSafe(name)

        // A family emoji is one character of 25 bytes: never cut inside it.
        let family = "👨‍👩‍👧‍👦"
        #expect(family.count == 1 && family.utf8.count == 25)
        let families = Self.name(String(repeating: family, count: 20))
        #expect(families == "2026-11-16 " + String(repeating: family, count: 9) + " (3f2a9c01)")
        Self.expectSafe(families)
    }

    /// The bound holds for the decomposed form too: "é" is 2 bytes composed and 3 decomposed.
    @Test func theBoundCountsTheDecomposedForm() {
        let name = Self.name(String(repeating: "é", count: 200))
        #expect(name.decomposedStringWithCanonicalMapping.utf8.count <= 255)
        // 233 / 3 = 77 characters.
        #expect(name == "2026-11-16 " + String(repeating: "é", count: 77) + " (3f2a9c01)")
        Self.expectSafe(name)
    }

    @Test func anEmptyTitleBecomesTheFileNameThenTheFallbackWord() {
        #expect(Self.name("", originalFileName: "scan 12.pdf") == "2026-11-16 scan 12.pdf (3f2a9c01)")
        #expect(Self.name("   ", originalFileName: "a/b.pdf") == "2026-11-16 a_b.pdf (3f2a9c01)")
        #expect(Self.name("", originalFileName: "") == "2026-11-16 Untitled (3f2a9c01)")
        #expect(ArchiveFormat.untitledFolderTitle == "Untitled")
    }

    @Test func equalTitlesDifferByTheirHex() {
        var taken: Set<String> = []
        let other = UUID(uuidString: "0BADF00D-1111-2222-3333-444455556666")!
        let first = ArchiveFolderNames.name(
            documentDate: Self.day, title: "Brief", originalFileName: "", instanceID: Self.instanceID,
            timeZone: Self.utc, taken: &taken)
        let second = ArchiveFolderNames.name(
            documentDate: Self.day, title: "Brief", originalFileName: "", instanceID: other, timeZone: Self.utc,
            taken: &taken)
        #expect(first == "2026-11-16 Brief (3f2a9c01)")
        #expect(second == "2026-11-16 Brief (0badf00d)")
    }

    /// The same 8 hex and titles that differ only in case or in normalization clash on a case- and
    /// normalization-insensitive file system: the second name takes more hex.
    @Test(arguments: [("Rechnung", "RECHNUNG"), ("Caf\u{E9}", "Cafe\u{301}"), ("Brief", "Brief")])
    func aClashOfTheHexUsesMoreOfIt(first: String, second: String) {
        var taken: Set<String> = []
        let sharedPrefix = UUID(uuidString: "3F2A9C01-7777-2222-3333-444455556666")!
        let one = ArchiveFolderNames.name(
            documentDate: Self.day, title: first, originalFileName: "", instanceID: Self.instanceID,
            timeZone: Self.utc, taken: &taken)
        let two = ArchiveFolderNames.name(
            documentDate: Self.day, title: second, originalFileName: "", instanceID: sharedPrefix,
            timeZone: Self.utc, taken: &taken)
        #expect(one.hasSuffix(" (3f2a9c01)"))
        #expect(two.hasSuffix(" (3f2a9c017)"))
        #expect(ArchiveFolderNames.folded(one) != ArchiveFolderNames.folded(two))
        Self.expectSafe(one)
        Self.expectSafe(two)
    }

    /// Each clash takes one more hex character; only records with the same `instanceID` (never two documents of one
    /// export) exhaust them and get a counter.
    @Test func theSameInstanceIDAgainTakesMoreHexThenACounter() {
        var taken: Set<String> = []
        let names = (0..<27).map { _ in
            ArchiveFolderNames.name(
                documentDate: Self.day, title: "A", originalFileName: "", instanceID: Self.instanceID,
                timeZone: Self.utc, taken: &taken)
        }
        #expect(names[0] == "2026-11-16 A (3f2a9c01)")
        #expect(names[1] == "2026-11-16 A (3f2a9c011)")
        #expect(names[24] == "2026-11-16 A (3f2a9c01111122223333444455556666)")
        #expect(names[25] == "2026-11-16 A (3f2a9c01111122223333444455556666 2)")
        #expect(names[26] == "2026-11-16 A (3f2a9c01111122223333444455556666 3)")
        #expect(Set(names.map(ArchiveFolderNames.folded)).count == 27)
    }

    /// The day is the document date's in the time zone the app shows dates in.
    @Test func aDateNearMidnightIsTheDayOfTheTimeZone() {
        let lateEvening = Date(timeIntervalSince1970: 1_794_785_400)  // 2026-11-15 23:30 UTC
        #expect(Self.name("A", date: lateEvening).hasPrefix("2026-11-15 "))
        #expect(
            Self.name("A", date: lateEvening, timeZone: TimeZone(identifier: "Europe/Berlin")!).hasPrefix("2026-11-16 ")
        )
        #expect(
            Self.name("A", date: lateEvening, timeZone: TimeZone(identifier: "America/Los_Angeles")!)
                .hasPrefix("2026-11-15 "))
        #expect(
            Self.name("A", date: lateEvening, timeZone: TimeZone(identifier: "Pacific/Kiritimati")!).hasPrefix(
                "2026-11-16 "))
    }

    @Test func theTopLevelFolderNameHasTheExportMinute() {
        #expect(
            ArchiveFormat.folderName(exportedAt: Date(timeIntervalSince1970: 1_794_835_920), timeZone: Self.utc)
                == "Dokumentum Archive 2026-11-16 1332")
        #expect(
            ArchiveFormat.folderName(
                exportedAt: Date(timeIntervalSince1970: 1_794_835_920), timeZone: TimeZone(identifier: "Europe/Berlin")!
            )
                == "Dokumentum Archive 2026-11-16 1432")
    }
}
