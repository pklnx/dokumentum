// A document's notes (pklnx/dokumentum-legacy#14): Markdown typed by hand, stored in `Document.notes` (schema V4). Every list read loads
// them (DW4), so their size is capped.

/// The caps of a document's notes (pklnx/dokumentum-legacy#14, Revision 1 R1.3, and the coordinator's decisions RN1 and G1). A note saves only
/// when both hold:
/// - `characters`, counted as `String.count` (grapheme clusters): what the editor's counter shows and what the user
///   reads as the limit;
/// - `utf8Bytes`, counted as `utf8.count`: what bounds the stored size. One grapheme cluster can hold any number of
///   combining scalars, so the character cap alone bounds no bytes.
///
/// German, English and CJK text (at most three bytes per character) reaches the character cap first; only text whose
/// characters average more than four bytes (emoji sequences, stacked combining marks) reaches the byte cap first.
///
/// **2,000 characters and 8,000 bytes since part 2 (pklnx/dokumentum-legacy#243):** gate G1 (c), measured again with part 2's real code in a
/// fresh process, peaked at about 560 MB on a save at 10,000 characters and 20,000 bytes, above the 250 MB limit the
/// coordinator fixed beforehand, so the caps dropped to the fallback decided with it (`NotesRefreshMeasurement`, figures
/// in docs/development/data-model.md). No build wrote a note before part 2, so no stored note is over the new caps.
///
/// **The read rule:** a stored note over either cap (from another build) is shown as it is, and is never cut or
/// written back; the editor keeps Save disabled until it is short enough.
public enum NoteLimits {
    /// The cap the user sees.
    public static let characters = 2_000
    /// The cap on the stored size.
    public static let utf8Bytes = 8_000
    /// From this many characters on, the editor shows its counter: 90 % of `characters`.
    public static let counterThreshold = characters / 10 * 9

    /// Which cap a note exceeds, if any.
    public enum Check: Hashable, Sendable {
        case fits
        /// More than `characters`; the bytes may be over too.
        case tooManyCharacters
        /// Within `characters`, but more than `utf8Bytes`.
        case tooManyBytes
    }

    /// The check of `note` as it would be stored.
    public static func check(_ note: String) -> Check {
        if note.count > characters { return .tooManyCharacters }
        return note.utf8.count > utf8Bytes ? .tooManyBytes : .fits
    }

    /// Both caps hold.
    public static func fits(_ note: String) -> Bool {
        check(note) == .fits
    }

    /// `note` as it is stored (pklnx/dokumentum-legacy#14, part 2): as typed, with only the trailing whitespace and newlines cut, so a blank
    /// note is `""`. The caps apply to this value.
    public static func stored(_ note: String) -> String {
        guard let last = note.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(note[...last])
    }
}
