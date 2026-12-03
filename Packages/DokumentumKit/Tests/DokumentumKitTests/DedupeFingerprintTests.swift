import DokumentumKit
import Foundation
import Testing

/// The text of a group's fingerprint (#32, part 3a, #38; plan rev 4, 1.3 and 4.1, N2): every snapshot field but `Key`
/// and the operations change it, the input order and the `Key`s do not, dates are bit-exact, sets are sorted.
struct DedupeFingerprintTests {
    typealias Row = DedupeRow

    /// A change of each property of the snapshot that is no key, by its name. Dates move by a part of a millisecond, to
    /// show that they are written bit-exact.
    static let changes: [String: @Sendable (inout Row) -> Void] = [
        "id": { $0.id = uuid(501) },
        "instanceID": { $0.instanceID = uuid(2) },
        "tiebreaker": { $0.tiebreaker = uuid(9_077) },
        "contentHash": { $0.contentHash = "other" },
        "originalFileName": { $0.originalFileName = "Mahnung.pdf" },
        "sourceRaw": { $0.sourceRaw = "scan" },
        "createdAt": { $0.createdAt = $0.createdAt.addingTimeInterval(0.000_1) },
        "modifiedAt": { $0.modifiedAt = $0.modifiedAt.addingTimeInterval(0.000_1) },
        "deletedAt": { $0.deletedAt = DedupeFixture.epoch },
        "processingStateRaw": { $0.processingStateRaw = "failed" },
        "title": { $0.title = "Mahnung" },
        "documentDate": { $0.documentDate = $0.documentDate.addingTimeInterval(0.000_1) },
        "isInbox": { $0.isInbox = false },
        "correspondent": { $0.correspondent = uuid(61) },
        "documentType": { $0.documentType = uuid(62) },
        "notes": { $0.notes = "mine" },
        "isFavorite": { $0.isFavorite = true },
        "deadlineDay": { $0.deadlineDay = "2026-12-01" },
        "deadlineLabel": { $0.deadlineLabel = "pay" },
        "deadlineSetAt": { $0.deadlineSetAt = DedupeFixture.epoch },
        "deadlineDoneAt": { $0.deadlineDoneAt = DedupeFixture.epoch },
        "deadlineDismissedDay": { $0.deadlineDismissedDay = "2026-12-02" },
        "archiveSerialNumber": { $0.archiveSerialNumber = 7 },
        "textSourceRaw": { $0.textSourceRaw = "ocr" },
        "pageCount": { $0.pageCount = 3 },
        "fileSize": { $0.fileSize = 1_001 },
        "linkedBlobs": { $0.linkedBlobs = [.file, .thumbnail] },
        "tags": { $0.tags = [uuid(71)] },
        "hasDanglingReference": { $0.hasDanglingReference = true },
    ]

    /// The text as the bytes Core hashes: `String ==` ignores canonical equivalence, which a hash does not.
    static func text(
        _ rows: [Row], _ operations: [DedupeOperation<Int>] = [], links: [Int: [BlobKind: String]] = [:]
    ) -> [UInt8] {
        Array(DedupeFingerprint.canonicalText(rows: rows, operations: operations, links: links).utf8)
    }

    static let pair = DedupeFixture.pair()

    /// Every property of the snapshot that the field rules name (and so every field of the row that a decision reads or
    /// ignores) changes the text. The properties come from `DedupeFieldRules`, so a field added to the snapshot has a
    /// rule (`DedupeFieldRulesTests`) and, here, fails until the fingerprint carries it.
    @Test func everyFieldOfTheSnapshotButTheKeyChangesTheText() {
        let named = Set(DedupeFieldRules.documentRow.values.flatMap(\.snapshot))
        #expect(Set(Self.changes.keys) == named, "a property has no change here, or a change names no property")
        let before = Self.text(Self.pair)
        for property in named.sorted() {
            guard let change = Self.changes[property] else { continue }
            var rows = Self.pair
            change(&rows[0])
            #expect(rows[0] != Self.pair[0], "\(property): the change changes nothing")
            #expect(Self.text(rows) != before, "\(property) does not change the text")
        }
    }

    /// The operations change it: none against one, another loser, two deletes.
    @Test func theOperationsChangeTheText() {
        let rows = [
            DedupeFixture.row(1, token: 1), DedupeFixture.row(2, token: 2) { $0.title = "second" },
            DedupeFixture.row(3, token: 3) { $0.title = "third" },
        ]
        let none = Self.text(rows)
        let oneDelete = Self.text(rows, [.delete(loser: 3, keeper: 1)])
        let otherLoser = Self.text(rows, [.delete(loser: 2, keeper: 1)])
        // The keeper's `Key` is not written; the minimal rows before the loser are (here: row 1 alone).
        #expect(Self.text(rows, [.delete(loser: 3, keeper: 2)]) == oneDelete)
        let two = Self.text(rows, [.delete(loser: 3, keeper: 1), .delete(loser: 2, keeper: 1)])
        #expect(Set([none, oneDelete, otherLoser, two]).count == 4)
    }

    /// The order of the rows and of the operations changes nothing.
    @Test func theInputOrderChangesNothing() {
        let rows = [
            DedupeFixture.row(1, token: 1), DedupeFixture.row(2, token: 2) { $0.title = "second" },
            DedupeFixture.row(3, token: 3) { $0.title = "third" },
        ]
        let operations: [DedupeOperation<Int>] = [.delete(loser: 3, keeper: 1), .delete(loser: 2, keeper: 1)]
        let expected = Self.text(rows, operations)
        for ordered in DedupeFixture.permutations(rows) {
            for sequence in DedupeFixture.permutations(operations) {
                #expect(Self.text(ordered, sequence) == expected)
            }
        }
    }

    /// Renaming every `Key` leaves the text unchanged: `Key` is per device and opaque, so it must not enter. The
    /// renaming also reverses the order of the keys, and operations name rows by the new keys.
    @Test func renamingEveryKeyChangesNothing() {
        let rows = [
            DedupeFixture.row(1, token: 1), DedupeFixture.row(2, token: 2) { $0.title = "second" },
            DedupeFixture.row(3, token: 3) { $0.title = "third" },
        ]
        let operations: [DedupeOperation<Int>] = [.delete(loser: 3, keeper: 1), .delete(loser: 2, keeper: 1)]
        let rename: (Int) -> Int = { 1_000 - $0 * 7 }
        let renamedRows = rows.map { row -> Row in
            var copy = row
            copy.key = rename(row.key)
            return copy
        }
        let renamedOperations = operations.map {
            DedupeOperation<Int>.delete(loser: rename($0.loser), keeper: rename($0.keeper))
        }
        #expect(Self.text(renamedRows, renamedOperations) == Self.text(rows, operations))
    }

    /// A link that moves (pklnx/dokumentum-legacy#408): Y's and Z's files swapped, a file replaced by another, a link dropped. `linkedBlobs`
    /// holds the same kinds in each, so only the identities tell them apart. *Counter-proof:* `rowText` without the
    /// identities (every case here reads the same).
    @Test func aMovedLinkChangesTheText() {
        let rows = [DedupeFixture.row(1, token: 1), DedupeFixture.row(2, token: 2)]
        let operations: [DedupeOperation<Int>] = [.delete(loser: 2, keeper: 1)]
        let paired: [Int: [BlobKind: String]] = [1: [.file: "f-Y", .text: "t-Y"], 2: [.file: "f-Z", .text: "t-Z"]]
        let swapped: [Int: [BlobKind: String]] = [1: [.file: "f-Z", .text: "t-Y"], 2: [.file: "f-Y", .text: "t-Z"]]
        let replaced: [Int: [BlobKind: String]] = [1: [.file: "f-X", .text: "t-Y"], 2: [.file: "f-Z", .text: "t-Z"]]
        let dropped: [Int: [BlobKind: String]] = [1: [.text: "t-Y"], 2: [.file: "f-Z", .text: "t-Z"]]
        let texts = [paired, swapped, replaced, dropped, [:]].map { Self.text(rows, operations, links: $0) }
        #expect(Set(texts).count == 5)
        // The kind matters too: the same identity as a thumbnail is another text.
        let asThumbnail: [Int: [BlobKind: String]] = [1: [.thumbnail: "f-Y", .text: "t-Y"], 2: paired[2]!]
        #expect(Self.text(rows, operations, links: asThumbnail) != Self.text(rows, operations, links: paired))
        // An identity is length-prefixed: one that holds a space moves no boundary.
        let spaced: [Int: [BlobKind: String]] = [1: [.file: "a b", .thumbnail: "c"]]
        let shifted: [Int: [BlobKind: String]] = [1: [.file: "a", .thumbnail: "b c"]]
        #expect(Self.text([rows[0]], links: spaced) != Self.text([rows[0]], links: shifted))
    }

    /// The identities follow their rows, not the input order, and renaming every `Key` (the links renamed with it)
    /// still changes nothing.
    @Test func theLinksDoNotDependOnInputOrderOrKeys() {
        let rows = [
            DedupeFixture.row(1, token: 1), DedupeFixture.row(2, token: 2) { $0.title = "second" },
            DedupeFixture.row(3, token: 3) { $0.title = "third" },
        ]
        let operations: [DedupeOperation<Int>] = [.delete(loser: 3, keeper: 1), .delete(loser: 2, keeper: 1)]
        let links: [Int: [BlobKind: String]] = [
            1: [.file: "f1", .thumbnail: "p1", .text: "t1"], 2: [.file: "f2"], 3: [.text: "t3"],
        ]
        let expected = Self.text(rows, operations, links: links)
        for ordered in DedupeFixture.permutations(rows) {
            #expect(Self.text(ordered, operations.reversed(), links: links) == expected)
        }
        let rename: (Int) -> Int = { 1_000 - $0 * 7 }
        let renamedRows = rows.map { row -> Row in
            var copy = row
            copy.key = rename(row.key)
            return copy
        }
        let renamedOperations = operations.map {
            DedupeOperation<Int>.delete(loser: rename($0.loser), keeper: rename($0.keeper))
        }
        let renamedLinks = Dictionary(uniqueKeysWithValues: links.map { (rename($0.key), $0.value) })
        #expect(Self.text(renamedRows, renamedOperations, links: renamedLinks) == expected)
    }

    /// Tied keepers (first review of pklnx/dokumentum-legacy#367, B1): two minimal rows with no tokens, in one `instanceID`, precede the loser.
    /// The planner names the first of them in `totalOrder`, which ends in `Key`, so renaming the keys moves the named
    /// keeper to the other row. The text must not move with it, in any input order: the tied keepers come in the order
    /// of the rows, so their texts must be sorted (delta review of pklnx/dokumentum-legacy#367, B2).
    @Test func renamingEveryKeyChangesNothingWhenKeepersAreTied() throws {
        let rows = [
            DedupeFixture.row(1, instance: 1, token: nil),
            DedupeFixture.row(2, instance: 1, token: nil) {
                $0.createdAt = DedupeFixture.epoch.addingTimeInterval(5)
            }, DedupeFixture.row(3, instance: 2, token: nil),
        ]
        let rename: [Int: Int] = [1: 20, 2: 10, 3: 30]
        let renamedRows = rows.map { row -> Row in
            var copy = row
            copy.key = rename[row.key]!
            return copy
        }
        let operations = DedupePlanner.plan(rows).plan.operations
        let renamedOperations = DedupePlanner.plan(renamedRows).plan.operations
        let keeper = try #require(operations.first?.keeper)
        let renamedKeeper = try #require(renamedOperations.first?.keeper)
        // The probe bites: the plans name different rows as keeper.
        #expect(keeper == 1 && renamedKeeper == 10)
        let expected = Self.text(rows, operations)
        #expect(Self.text(renamedRows, renamedOperations) == expected)
        // Every input order, with and without the renaming, planned from the rows in that order.
        for input in [rows, renamedRows] {
            for ordered in DedupeFixture.permutations(input) {
                let planned = DedupePlanner.plan(ordered).plan.operations
                for sequence in DedupeFixture.permutations(planned) {
                    #expect(Self.text(ordered, sequence) == expected)
                }
            }
        }
    }

    /// Two rows that differ in nothing but their `Key` have one text each, and two such rows are not one: the number of
    /// rows is written, so a group of two equal copies is not a group of one.
    @Test func equalRowsCountAsManyRows() {
        let one = Self.text([DedupeFixture.row(1, token: 1)])
        let two = Self.text([DedupeFixture.row(1, token: 1), DedupeFixture.row(2, token: 1)])
        #expect(one != two)
    }

    /// Dates are bit-exact: two dates a part of a millisecond apart, and two that `Date` would call equal only after
    /// rounding, give two texts. `createdAt` is carried and never read by the planner, yet it is part of the view.
    @Test func datesAreBitExact() {
        for date in DedupeFixture.awkwardDates {
            var changed = Self.pair
            changed[0].modifiedAt = date
            var next = changed
            next[0].modifiedAt = Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.nextUp)
            #expect(Self.text(changed) != Self.text(next))
        }
    }

    /// A set is written sorted: two sets of equal members have one text, however they iterate. Forty tags are two sets
    /// that iterate in another order almost surely; two blobs and two tags are pinned in the golden text below.
    @Test func setsAreSorted() {
        let tags = (1...40).map { uuid($0) }
        var rowA = DedupeFixture.row(1, token: 1)
        var rowB = rowA
        rowA.tags = Set(tags)
        rowB.tags = Set(tags.reversed())
        #expect(Self.text([rowA]) == Self.text([rowB]))
        var blobsA = rowA
        var blobsB = rowA
        blobsA.linkedBlobs = [.file, .thumbnail, .text]
        blobsB.linkedBlobs = [.text, .thumbnail, .file]
        #expect(Self.text([blobsA]) == Self.text([blobsB]))
    }

    /// The sort is by UTF-8 bytes (second review of pklnx/dokumentum-legacy#367, N1): two titles that are canonically equivalent and differ in
    /// bytes sort by their bytes, so the text does not depend on the input order. `String`'s own order would call them
    /// equal and keep the input order.
    @Test func rowsAreSortedByTheirBytes() {
        let first = DedupeFixture.row(1, token: 1) { $0.title = "a\u{0301}\u{0323}" }
        let second = DedupeFixture.row(2, token: 1) { $0.title = "a\u{0323}\u{0301}" }
        #expect(first.title == second.title)
        #expect(Array(first.title.utf8) != Array(second.title.utf8))
        #expect(Self.text([first, second]) == Self.text([second, first]))
    }

    /// A string moves no boundary: a character that moves from one field to its neighbour is another text.
    @Test func stringsAreLengthPrefixed() {
        var one = DedupeFixture.row(1, token: 1)
        var other = one
        one.title = "ab"
        one.notes = "c"
        other.title = "a"
        other.notes = "bc"
        #expect(Self.text([one]) != Self.text([other]))
        // Neighbouring fields with a space in the value: without the prefix, "a b" "c" reads as "a" "b c".
        var spaced = DedupeFixture.row(1, token: 1)
        var shifted = spaced
        spaced.deadlineDay = "a b"
        spaced.deadlineLabel = "c"
        shifted.deadlineDay = "a"
        shifted.deadlineLabel = "b c"
        #expect(Self.text([spaced]) != Self.text([shifted]))
        // A line break or a separator inside a value is no structure.
        var odd = one
        odd.title = "a\nrows 9 \(one.notes)"
        #expect(Self.text([odd]) != Self.text([one]))
        // A value of `nil` is not the empty or the zero value.
        var zero = one
        var none = one
        zero.deadlineSetAt = Date(timeIntervalSinceReferenceDate: 0)
        none.deadlineSetAt = nil
        #expect(Self.text([zero]) != Self.text([none]))
    }

    /// The text starts with its format version, and one row's text is pinned. A change of the text without a new
    /// `formatVersion` would give a build that stored the old hashes a new text with no notice; this test fails then,
    /// and the change must name its version.
    @Test func theFormatIsPinned() {
        #expect(DedupeFingerprint.formatVersion == 2)
        var row = DedupeFixture.row(1, token: 1)
        row.tags = [uuid(72), uuid(71)]
        row.deletedAt = DedupeFixture.epoch
        row.notes = "Ä\n"
        let date = "41c85399a0000000"
        let fields = [
            "00000000-0000-0000-0000-0000000001F4", "00000000-0000-0000-0000-000000000001",
            "+00000000-0000-0000-0000-000000002329", "4:hash", "12:Rechnung.pdf", "4:file", date, date, "+" + date,
            "4:done", "8:Rechnung", date,
            "1", "-",
            "-", "3:Ä\n", "0", "0:", "0:", "-", "-", "0:", "0", "7:pdfText", "2", "1000", "[4:file,4:text,9:thumbnail]",
            "[36:00000000-0000-0000-0000-000000000047,36:00000000-0000-0000-0000-000000000048]", "0", "-", "-", "-",
        ]
        let expected = ["dedupe-fingerprint v2", "rows 1", fields.joined(separator: " "), "operations 0"]
        #expect(Self.text([row]) == Array(expected.joined(separator: "\n").utf8))
        // The linked blobs' identities close the row, in `BlobKind.allCases` order (file, thumbnail, text).
        var linkedFields = fields
        linkedFields.replaceSubrange((fields.count - 3)..., with: ["3:f-1", "-", "4:t 1\n"])
        let linked = ["dedupe-fingerprint v2", "rows 1", linkedFields.joined(separator: " "), "operations 0"]
        #expect(
            Self.text([row], links: [1: [.text: "t 1\n", .file: "f-1"]])
                == Array(linked.joined(separator: "\n").utf8))
        // An operation is the loser's row text, then the texts of the minimal rows before it, each with its length.
        let rowText = fields.joined(separator: " ")
        let loser = "\(rowText.utf8.count):\(rowText)"
        let alone = Self.text([row], [.delete(loser: 1, keeper: 1)])
        #expect(alone == Array((expected.dropLast() + ["operations 1", loser + ">[]"]).joined(separator: "\n").utf8))
        var keeper = row
        keeper.key = 0
        keeper.instanceID = uuid(0)
        var keeperFields = fields
        keeperFields[1] = uuid(0).uuidString
        let keeperText = keeperFields.joined(separator: " ")
        let withKeeper = Self.text([row, keeper], [.delete(loser: 1, keeper: 0)])
        let expectedKeeper = loser + ">[\(keeperText.utf8.count):\(keeperText)]"
        #expect(String(decoding: withKeeper, as: UTF8.self).hasSuffix("operations 1\n" + expectedKeeper))
    }
}
