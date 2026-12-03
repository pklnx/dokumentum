import Foundation

/// The text a group's fingerprint is made of (#32, part 3a, #38; plan rev 4, 1.3, "The fingerprint (N2)"). Kit builds
/// the text, Core hashes it with SHA-256 (as `SpotlightFingerprint` does; never `hashValue`, which is seeded per
/// process) and stores the hash in the group's `DedupeSighting`. Any change of the text restarts that group's settle.
///
/// **What is in it.** The group's rows, **every field of `DedupeSnapshot` except `Key`**, the operations the planner
/// names for the group, and **the identity of each blob a row links** (pklnx/dokumentum-legacy#408, version 2): `linkedBlobs` holds only the
/// kinds, so a link that moves from one blob to another of the same kind (pass 4's relink, the mirroring's re-pairing,
/// an old build's relink) changed no text, and the settle did not start again, while the cascade of a delete takes
/// whatever blob the loser links on each store. The identities are opaque per-device strings from Core (the blob's
/// encoded `PersistentIdentifier`), written per row in `BlobKind.allCases` order, length-prefixed, `-` for none.
/// `DedupeFingerprintTests` goes through `DedupeFieldRules`, so a field the snapshot gains cannot be left out
/// unnoticed.
///
/// **What is not.** `Key` is per device and opaque (`PersistentIdentifier`): it names one keeper among tied keepers, and
/// it never decides what is deleted. The text is the same when every `Key` is renamed (the blob identities are the
/// blobs', not the rows', and they enter through the row texts). **An operation is written as the
/// loser's row text and the sorted texts of every minimal row that precedes it** (the tied keepers), not as the keeper
/// it names: that keeper is the first of the tied ones in `totalOrder`, which ends in `Key`, so writing its text would
/// let a renamed `Key` change the text (first review of pklnx/dokumentum-legacy#367, B1). The set of keepers follows from the rows and
/// `CopyOrder.precedes` alone and holds no `Key`. So a planner change shows in the operations only where it changes
/// which rows lose, or changes `CopyOrder.precedes`; which of the tied keepers it names does not show. The keepers'
/// texts are sorted, and so are the operations.
///
/// **Stable on one device, across launches.** Sightings are per device, so the text need not be the same on two devices.
/// It must be the same for the same rows in any input order, so the rows are sorted by their own text (UTF-8 bytes), and
/// it must not depend on a process (no `hashValue`, no `Set` or `Dictionary` order, no `description` of a value whose
/// format a toolchain may change).
///
/// - **Strings** are length-prefixed (UTF-8 bytes), so no value can move a boundary.
/// - **Dates** are written bit-exact (the bit pattern of `timeIntervalSinceReferenceDate`): a date that differs in a
///   sub-millisecond part is another view of the group.
/// - **Sets** (`tags`, `linkedBlobs`) are sorted.
/// - **A format version** starts the text. Changing the text in any way changes `formatVersion`, which restarts every
///   settle once. Nothing stores a fingerprint before part 3c, so a change before then needs no new version. Version 2
///   (pklnx/dokumentum-legacy#408) added the blob identities.
public enum DedupeFingerprint {
    /// The version of this format. A new one restarts every settle once.
    public static let formatVersion = 2

    /// The canonical text of one group: the `rows` that share an `id`, the `operations` that name them, and `links`, the
    /// opaque identity of each blob a row links, by row `Key` and kind (a row or kind not in it links none). Rows or
    /// operations of other groups are the caller's mistake and are not checked.
    public static func canonicalText<Key: Hashable & Comparable & Sendable>(
        rows: [DedupeSnapshot<Key>], operations: [DedupeOperation<Key>], links: [Key: [BlobKind: String]] = [:]
    ) -> String {
        let rowTexts = rows.map { rowText($0, links: links[$0.key] ?? [:]) }
        let texts = Dictionary(zip(rows.map(\.key), rowTexts), uniquingKeysWith: { first, _ in first })
        // Which rows are minimal, and which of them precede a loser, follows from the rows alone (`precedes` reads no
        // `Key`). An operation's own keeper is the first of them in `totalOrder`, which ends in `Key`: it is not written.
        let minimal = rows.filter { row in !rows.contains { $0.precedes(row) } }
        // An operation whose loser is not in `rows` is written with an empty text and no keepers, so a plan that names a
        // row the group lacks still differs from one that does not.
        let pairs = operations.map { operation -> String in
            guard let loser = rows.first(where: { $0.key == operation.loser }), let loserText = texts[loser.key] else {
                return "\(lengthPrefixed(""))>[]"
            }
            let keepers = minimal.filter { $0.precedes(loser) }.compactMap { texts[$0.key] }
            return "\(lengthPrefixed(loserText))>" + set(keepers, lengthPrefixed)
        }
        let lines =
            ["dedupe-fingerprint v\(formatVersion)"] + ["rows \(rows.count)"] + sortedBytewise(rowTexts)
            + ["operations \(operations.count)"] + sortedBytewise(pairs)
        return lines.joined(separator: "\n")
    }

    /// One row, every field but `Key`, in a fixed order, then the identity of each blob it links.
    static func rowText<Key>(_ row: DedupeSnapshot<Key>, links: [BlobKind: String]) -> String {
        let fields: [String] = [
            uuid(row.id), uuid(row.instanceID), optional(row.tiebreaker, uuid), string(row.contentHash),
            string(row.originalFileName), string(row.sourceRaw), date(row.createdAt),
            date(row.modifiedAt), optional(row.deletedAt, date), string(row.processingStateRaw), string(row.title),
            date(row.documentDate), bool(row.isInbox), optional(row.correspondent, uuid),
            optional(row.documentType, uuid),
            string(row.notes), bool(row.isFavorite), string(row.deadlineDay), string(row.deadlineLabel),
            optional(row.deadlineSetAt, date), optional(row.deadlineDoneAt, date), string(row.deadlineDismissedDay),
            String(row.archiveSerialNumber), string(row.textSourceRaw), String(row.pageCount), String(row.fileSize),
            set(row.linkedBlobs.map(\.rawValue), string), set(row.tags.map(\.uuidString), string),
            bool(row.hasDanglingReference),
        ]
        let blobs = BlobKind.allCases.map { kind in links[kind].map(lengthPrefixed) ?? "-" }
        return (fields + blobs).joined(separator: " ")
    }

    // MARK: Encodings

    private static func uuid(_ value: UUID) -> String { value.uuidString }
    private static func bool(_ value: Bool) -> String { value ? "1" : "0" }
    private static func date(_ value: Date) -> String {
        String(value.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
    }
    private static func string(_ value: String) -> String { lengthPrefixed(value) }
    private static func lengthPrefixed(_ value: String) -> String { "\(value.utf8.count):\(value)" }

    /// `-` for `nil`, `+` and the value otherwise, so `nil` never reads as a value.
    private static func optional<Value>(_ value: Value?, _ encode: (Value) -> String) -> String {
        value.map { "+" + encode($0) } ?? "-"
    }

    /// A set as `[a,b]` with its members encoded and sorted bytewise.
    private static func set(_ members: [String], _ encode: (String) -> String) -> String {
        "[" + sortedBytewise(members.map(encode)).joined(separator: ",") + "]"
    }

    /// Sorted by UTF-8 bytes: `String`'s own order compares canonical equivalents, which is no format.
    private static func sortedBytewise(_ values: [String]) -> [String] {
        values.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }
}
