// A document's archive serial number (pklnx/dokumentum-legacy#14): the number written on the paper original, so the paper can be found
// from the archive and the other way round. The model stores it as an `Int` (`Document.archiveSerialNumber`, schema
// V4), `0` for none.

/// An archive serial number ("ASN 42"): a number from 1 to 999,999, which fits a six-digit label.
///
/// **The read rule** (like the deadline day's): `init(storedValue:)` reads `0`, and any value outside `range` (from
/// another build), as no number. The caller never writes such a value back, so the stored value stays as it is.
///
/// Numbers are not unique in the store (CloudKit allows no constraint). The editor refuses a number another document
/// already has; a number given out on two devices offline is shown after sync and never rewritten (pklnx/dokumentum-legacy#14, part 3).
public struct SerialNumber: Hashable, Comparable, Sendable, CustomStringConvertible {
    /// The numbers a document can have.
    public static let range = 1...999_999
    /// What the model stores for no number.
    public static let noneStoredValue = 0
    /// The prefix of the label and of the search forms; not localized.
    public static let prefix = "ASN"

    public let value: Int

    /// `nil` outside `range`.
    public init?(_ value: Int) {
        guard Self.range.contains(value) else { return nil }
        self.value = value
    }

    /// Reads a stored value by the read rule: `0` and every value outside `range` read as `nil`.
    public init?(storedValue: Int) {
        self.init(storedValue)
    }

    /// Reads what a user typed into the search field or the number field: optional whitespace around it, an optional
    /// `ASN` prefix in any case with optional whitespace after it, then ASCII digits only, leading zeros allowed. "42",
    /// "0042", "ASN 42", "asn42" and " 42 " read as 42; "4 2", "42a", "-42", "+42", "ASN" alone, "0" and "1000000"
    /// read as `nil`.
    public init?(query: String) {
        var rest = Substring(query).drop { $0.isWhitespace }
        while let last = rest.last, last.isWhitespace { rest = rest.dropLast() }
        if rest.prefix(Self.prefix.count).uppercased() == Self.prefix {
            rest = rest.dropFirst(Self.prefix.count).drop { $0.isWhitespace }
        }
        guard !rest.isEmpty else { return nil }
        var value = 0
        for character in rest {
            guard let ascii = character.asciiValue, (48...57).contains(ascii) else { return nil }
            value = value * 10 + Int(ascii - 48)
            // Past the range already: stop before an overflow on a long run of digits.
            guard value <= Self.range.upperBound else { return nil }
        }
        self.init(value)
    }

    /// What the model stores.
    public var storedValue: Int { value }

    /// The label the app shows, "ASN 42" (pklnx/dokumentum-legacy#14, Q2: the plain number, no padding).
    public var label: String { "\(Self.prefix) \(value)" }

    /// The forms the in-app search indexes besides the plain number: "ASN 42" and "ASN42". "0042" is found through
    /// `init(query:)`, which also matches by the number.
    public var searchForms: [String] { [label, "\(Self.prefix)\(value)"] }

    public var description: String { String(value) }

    public static func < (lhs: SerialNumber, rhs: SerialNumber) -> Bool { lhs.value < rhs.value }
}
