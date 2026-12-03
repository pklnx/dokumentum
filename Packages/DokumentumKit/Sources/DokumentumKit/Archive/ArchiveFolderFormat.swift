import Foundation

/// The archive folder format 1.0 (pklnx/dokumentum-legacy#17, part 1; the normative text is `docs/development/archive-format.md`): a folder a
/// person can read without the app.
///
/// ```
/// Dokumentum Archive 2026-11-16 1432/
///   README.txt
///   manifest.json                      written last; `complete: true`
///   tags.json, correspondents.json, document-types.json, saved-views.json
///   documents/<folder>/                document.pdf, document.json, text.txt
///   trash/<folder>/                    the same, for documents in the Trash
/// ```
///
/// A folder without `manifest.json`, with `complete` other than `true`, or named `….partial` is incomplete: an export
/// that was stopped (a killed process leaves its `….partial` folder).
public enum ArchiveFormat {
    /// `manifest.json`'s `format`.
    public static let name = "dokumentum-archive"
    /// `manifest.json`'s `version`. A reader of 1.x reads every 1.y (it ignores keys it does not know) and refuses a
    /// higher major version.
    public static let version = "1.0"
    /// The major version this build reads.
    public static let majorVersion = 1

    public static let readmeFile = "README.txt"
    public static let manifestFile = "manifest.json"
    public static let tagsFile = "tags.json"
    public static let correspondentsFile = "correspondents.json"
    public static let documentTypesFile = "document-types.json"
    public static let savedViewsFile = "saved-views.json"
    public static let documentsFolder = "documents"
    public static let trashFolder = "trash"
    public static let pdfFile = "document.pdf"
    public static let documentFile = "document.json"
    public static let textFile = "text.txt"
    /// The suffix of the folder an export writes into before it is complete.
    public static let partialSuffix = ".partial"

    /// The name of the top-level folder: `Dokumentum Archive yyyy-MM-dd HHmm` in `timeZone`. Not localized, as the
    /// README (pklnx/dokumentum-legacy#17, part 2's strings, pklnx/dokumentum-legacy#270).
    public static func folderName(exportedAt date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let day = ArchiveDate.dayString(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
        return "Dokumentum Archive \(day) \(pad(parts.hour ?? 0, 2))\(pad(parts.minute ?? 0, 2))"
    }

    /// The encoder of every JSON file: UTF-8, keys sorted, pretty-printed, slashes unescaped, dates as
    /// `ArchiveDate` strings. Absent optionals are written as `null` by the records themselves.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(ArchiveDate.string(from: date))
        }
        return encoder
    }

    /// The decoder of every JSON file: dates as `ArchiveDate` strings; a key it does not know is ignored.
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            guard let date = ArchiveDate.date(from: string) else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "not a date of the archive format")
            }
            return date
        }
        return decoder
    }

    /// **The properties of the schema that are not a key in the JSON**, by entity and property, with the reason. One
    /// list: the exporter's completeness test walks the current schema and requires every entity's every attribute
    /// and relationship to be a key of its JSON object or listed here, and `archive-format.md` mirrors it. Where an
    /// entity's records go: `Document` is `document.json`, its `DocumentFile` and `DocumentText` are its `file` and
    /// `text` objects, `Tag`, `Correspondent`, `DocumentType` and `SavedView` are the entries of their files.
    public static let propertiesNotInJSON: [String: [String: String]] = [
        "Document": [
            "processingDeviceID": "device-local: the device that claimed the document for processing",
            "processingClaimedAt": "device-local: when that device claimed it",
            "thumbnail": "thumbnails are left out: they are rebuilt from the PDF",
            "tiebreaker": "device-independent copy order, not part of the format: an import makes a new one",
        ],
        "DocumentFile": [
            "pdfData": "the bytes are the file document.pdf, not a JSON value",
            "documentID": "the document's own folder is the link",
            "document": "the document's own folder is the link",
        ],
        "DocumentText": [
            "extractedText": "the text is the file text.txt, not a JSON value",
            "documentID": "the document's own folder is the link",
            "document": "the document's own folder is the link",
        ],
        "DocumentThumbnail": [
            "id": "thumbnails are left out: they are rebuilt from the PDF",
            "instanceID": "thumbnails are left out: they are rebuilt from the PDF",
            "createdAt": "thumbnails are left out: they are rebuilt from the PDF",
            "documentID": "thumbnails are left out: they are rebuilt from the PDF",
            "imageData": "thumbnails are left out: they are rebuilt from the PDF",
            "document": "thumbnails are left out: they are rebuilt from the PDF",
        ],
        "Tag": [
            "children": "the inverse of parent, which each tag names",
            "documents": "the inverse of tags, which each document.json names",
            "tiebreaker": "device-independent copy order, not part of the format: an import makes a new one",
        ],
        "Correspondent": [
            "documents": "the inverse of correspondent, which each document.json names",
            "tiebreaker": "device-independent copy order, not part of the format: an import makes a new one",
        ],
        "DocumentType": [
            "documents": "the inverse of documentType, which each document.json names",
            "tiebreaker": "device-independent copy order, not part of the format: an import makes a new one",
        ],
        "SavedView": [
            "tiebreaker": "device-independent copy order, not part of the format: an import makes a new one"
        ],
    ]

    /// Keys of `document.json` that are no property of the schema: the written PDF's checksum and size, so the
    /// backup can be checked without the app.
    public static let documentKeysBeyondSchema: Set<String> = ["pdfSHA256", "pdfByteCount"]

    /// The title of a folder whose document has neither a title nor an original file name. Not localized, as the
    /// README (pklnx/dokumentum-legacy#17, part 2's strings, pklnx/dokumentum-legacy#270).
    public static let untitledFolderTitle = "Untitled"

    static func pad(_ value: Int, _ width: Int) -> String {
        let digits = String(value.magnitude)
        return (value < 0 ? "-" : "") + String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

/// The dates of the archive: ISO 8601 in UTC with milliseconds, `2026-11-16T13:32:05.123Z`, **rounded down** (toward
/// the past) to the millisecond, also before 1970 (`1969-12-31T23:59:59.999Z` for a moment 0.3 ms before 1970). So
/// two records whose `createdAt` differ by less than a millisecond can read as equal; the archive's order then falls
/// to `instanceID`.
///
/// A value one microsecond or less below a whole millisecond counts as that millisecond, as `SavedViewOrder` reads
/// it: a date the CloudKit mirroring brought back as exactly `n` ms can arrive a rounding error below it. Years outside
/// 0000…9999 are written with a sign and at least four digits (`-0001`, `+10000`).
public enum ArchiveDate {
    private static let millisecondsPerDay: Int64 = 86_400_000

    /// The widest years a string may name: the years with a moment an `Int64` of milliseconds holds — the first
    /// moment of `+292278994` is the last that fits `Int64.max`, the last of `-292275055` the first that fits
    /// `Int64.min`. The writer's `milliseconds` (an `Int64`; a date beyond clamps into it) names no wider year, so a
    /// wider one is not of this format: `date(from:)` returns `nil` for it — the reader then reports the file
    /// unreadable — instead of trapping, which `days * millisecondsPerDay` would do just above 292,000,000 years and
    /// the day arithmetic itself at far larger ones. A moment of the two boundary years that does not fit is refused
    /// by the checked arithmetic in `date(from:)`.
    private static let yearLimits: ClosedRange<Int64> = -292_275_055...292_278_994

    /// `date` in whole milliseconds since 1970, rounded down; a date beyond the range of `Int64` clamps. The reverse,
    /// `date(from:)`, builds its `Date` through `CopyDates.date(milliseconds:)`, the function that gives every
    /// document its whole-millisecond dates (pklnx/dokumentum-legacy#339).
    public static func milliseconds(_ date: Date) -> Int64 {
        let value = (date.timeIntervalSince1970 * 1_000 + 0.001).rounded(.down)
        return Int64(exactly: value) ?? (value < 0 ? Int64.min / 2 : Int64.max / 2)
    }

    public static func string(from date: Date) -> String {
        let milliseconds = milliseconds(date)
        let days = floorDivision(milliseconds, millisecondsPerDay)
        var rest = milliseconds - days * millisecondsPerDay
        let (year, month, day) = civil(fromDays: days)
        let hour = rest / 3_600_000
        rest -= hour * 3_600_000
        let minute = rest / 60_000
        rest -= minute * 60_000
        let second = rest / 1_000
        let millisecond = rest - second * 1_000
        let p = ArchiveFormat.pad
        return
            "\(yearString(year))-\(p(Int(month), 2))-\(p(Int(day), 2))T\(p(Int(hour), 2)):\(p(Int(minute), 2)):"
            + "\(p(Int(second), 2)).\(p(Int(millisecond), 3))Z"
    }

    /// Reads exactly the form `string(from:)` writes; anything else is `nil`. The `Date` is built by `CopyDates` (at or
    /// just above the millisecond), the same function `Document.init` and `touch` use, so an original and its
    /// importer copy carry the same bits (pklnx/dokumentum-legacy#339). The string a date gives back is unchanged.
    public static func date(from string: String) -> Date? {
        var text = Substring(string)
        var sign: Int64 = 1
        var yearDigits = 4
        if let first = text.first, first == "-" || first == "+" {
            sign = first == "-" ? -1 : 1
            text = text.dropFirst()
            yearDigits = text.prefix { $0.isASCII && $0.isNumber }.count
            guard yearDigits >= 4 else { return nil }
        }
        let rest = text.dropFirst(yearDigits)
        guard let year = number(text.prefix(yearDigits)), rest.count == 20 else { return nil }
        guard yearLimits.contains(sign * year) else { return nil }
        let characters = Array(rest)
        guard characters[0] == "-", characters[3] == "-", characters[6] == "T", characters[9] == ":",
            characters[12] == ":", characters[15] == ".", characters[19] == "Z",
            let month = number(rest.dropFirst(1).prefix(2)), let day = number(rest.dropFirst(4).prefix(2)),
            let hour = number(rest.dropFirst(7).prefix(2)), let minute = number(rest.dropFirst(10).prefix(2)),
            let second = number(rest.dropFirst(13).prefix(2)), let millisecond = number(rest.dropFirst(16).prefix(3)),
            (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 60
        else { return nil }
        let days = days(fromCivil: sign * year, month, day)
        guard civil(fromDays: days) == (sign * year, month, day) else { return nil }
        let (dayMilliseconds, dayOverflow) = days.multipliedReportingOverflow(by: millisecondsPerDay)
        guard !dayOverflow else { return nil }
        let (total, overflow) = dayMilliseconds.addingReportingOverflow(
            hour * 3_600_000 + minute * 60_000 + second * 1_000 + millisecond)
        guard !overflow else { return nil }
        return CopyDates.date(milliseconds: total)
    }

    /// `yyyy-MM-dd`.
    static func dayString(year: Int, month: Int, day: Int) -> String {
        "\(yearString(Int64(year)))-\(ArchiveFormat.pad(month, 2))-\(ArchiveFormat.pad(day, 2))"
    }

    private static func yearString(_ year: Int64) -> String {
        if (0...9999).contains(year) { return ArchiveFormat.pad(Int(year), 4) }
        return (year < 0 ? "-" : "+") + ArchiveFormat.pad(Int(year.magnitude), 4)
    }

    private static func number(_ text: Substring) -> Int64? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int64(text)
    }

    private static func floorDivision(_ value: Int64, _ divisor: Int64) -> Int64 {
        let quotient = value / divisor
        return value % divisor < 0 ? quotient - 1 : quotient
    }

    // The proleptic Gregorian calendar by days since 1970-01-01 (H. Hinnant's `civil_from_days` and
    // `days_from_civil`), so no calendar object and no era are involved.
    private static func civil(fromDays days: Int64) -> (Int64, Int64, Int64) {
        let shifted = days + 719_468
        let era = floorDivision(shifted, 146_097)
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }

    private static func days(fromCivil year: Int64, _ month: Int64, _ day: Int64) -> Int64 {
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = floorDivision(shiftedYear, 400)
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}
