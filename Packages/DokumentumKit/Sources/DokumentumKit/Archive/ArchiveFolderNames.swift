import Foundation

/// The name of a document's folder in `documents/` or `trash/`: `<documentDate yyyy-MM-dd> <title> (<8 hex>)`, such
/// as `2026-11-16 Stromrechnung (3f2a9c01)`.
///
/// - **The date** is the document date's day in `timeZone`: the app passes the time zone it shows dates in (the
///   current one).
/// - **The title** is the document's title without the whitespace around it; an empty one becomes the original file
///   name, then `ArchiveFormat.untitledFolderTitle`. In it, every character a file system or another platform refuses
///   or reads specially is replaced by `_`: `/ : \ * ? " < > |` and control characters (a character that holds such a
///   scalar is replaced whole), a leading `.`, and trailing dots and spaces. It is cut at a character (grapheme)
///   boundary so the whole name stays within 255 UTF-8 bytes, in its composed and its decomposed form alike (APFS
///   counts bytes as given, HFS+ and some servers decompose).
/// - **The 8 hex** are the first characters of the `instanceID`, lowercase. A name that clashes with one already
///   taken in the same folder, compared case- and normalization-insensitively, uses more of them (9, 10, … 32).
public enum ArchiveFolderNames {
    /// The longest name in UTF-8 bytes.
    public static let maximumBytes = 255
    /// The characters replaced in a title, besides control characters.
    public static let replacedCharacters: Set<Character> = ["/", ":", "\\", "*", "?", "\"", "<", ">", "|"]
    /// What a replaced character becomes.
    public static let replacement: Character = "_"

    /// The folder name of one document; `taken` holds the folded names already used in the same folder and gets
    /// this one.
    public static func name(
        documentDate: Date, title: String, originalFileName: String, instanceID: UUID, timeZone: TimeZone,
        taken: inout Set<String>
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: documentDate)
        let day = ArchiveDate.dayString(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
        let hex = instanceID.uuidString.lowercased().filter { $0 != "-" }
        let source = [normalizedTitle(title), normalizedTitle(originalFileName)].first { !$0.isEmpty }
        let shown = source ?? ArchiveFormat.untitledFolderTitle
        for length in 8...hex.count {
            let name = compose(day: day, title: shown, hex: String(hex.prefix(length)))
            if taken.insert(folded(name)).inserted { return name }
        }
        // Only a second document with the same `instanceID` gets here; the exporter writes one per `instanceID`.
        var counter = 2
        while true {
            let name = compose(day: day, title: shown, hex: "\(hex) \(counter)")
            if taken.insert(folded(name)).inserted { return name }
            counter += 1
        }
    }

    /// The form two names are compared in: case-folded and composed, as a case- and normalization-insensitive file
    /// system compares them.
    public static func folded(_ name: String) -> String {
        name.folding(options: [.caseInsensitive], locale: nil).precomposedStringWithCanonicalMapping
    }

    /// The byte count that bounds a name: the larger of its composed and decomposed UTF-8 forms.
    public static func byteCount(_ name: String) -> Int {
        max(
            name.precomposedStringWithCanonicalMapping.utf8.count,
            name.decomposedStringWithCanonicalMapping.utf8.count)
    }

    private static func compose(day: String, title: String, hex: String) -> String {
        let prefix = "\(day) "
        let suffix = " (\(hex))"
        let budget = maximumBytes - byteCount(prefix) - byteCount(suffix)
        return prefix + safeTitle(title, budget: budget) + suffix
    }

    /// The title with the replaced characters replaced, cut to `budget` bytes, then a leading `.` and trailing dots
    /// and spaces replaced (a cut can leave a trailing space).
    static func safeTitle(_ title: String, budget: Int) -> String {
        var characters: [Character] = []
        var used = 0
        for character in title.precomposedStringWithCanonicalMapping {
            let safe = isReplaced(character) ? replacement : character
            let bytes = byteCount(String(safe))
            if used + bytes > budget { break }
            characters.append(safe)
            used += bytes
        }
        // A first character larger than the whole budget (thousands of combining marks) leaves nothing.
        if characters.isEmpty { characters = [replacement] }
        if characters.first == "." { characters[0] = replacement }
        var index = characters.count - 1
        while index >= 0, characters[index] == "." || characters[index] == " " {
            characters[index] = replacement
            index -= 1
        }
        return String(characters)
    }

    private static func isReplaced(_ character: Character) -> Bool {
        replacedCharacters.contains(character)
            || character.unicodeScalars.contains {
                $0.properties.generalCategory == .control || replacedCharacters.contains(Character($0))
            }
    }
}
