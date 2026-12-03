import DokumentumKit
import Foundation
import Testing

/// Rows for the dedupe tests (#281, part 2): `Row` keys are plain integers, the way a test names a record.
typealias DedupeRow = DedupeSnapshot<Int>

enum DedupeFixture {
    /// The group the rows share unless a test says otherwise.
    static let group = uuid(500)
    static let epoch = Date(timeIntervalSince1970: 1_794_571_200)

    /// A processed, complete, unfiled document, the same on every copy: every condition of the table is met, so a copy
    /// that another copy precedes goes. `token` and `instance` name its place in the order; tokens sort by number.
    static func row(
        _ key: Int, instance: Int = 1, token: Int?, group: UUID = group, _ edit: (inout DedupeRow) -> Void = { _ in }
    ) -> DedupeRow {
        var row = DedupeRow(
            key: key, id: group, instanceID: uuid(instance), tiebreaker: token.map { uuid(9_000 + $0) },
            contentHash: "hash", originalFileName: "Rechnung.pdf", sourceRaw: "file", createdAt: epoch,
            modifiedAt: epoch, deletedAt: nil, processingStateRaw: "done",
            title: "Rechnung", documentDate: epoch, isInbox: true, correspondent: nil, documentType: nil, notes: "",
            isFavorite: false, deadlineDay: "", deadlineLabel: "", deadlineSetAt: nil, deadlineDoneAt: nil,
            deadlineDismissedDay: "", archiveSerialNumber: 0, textSourceRaw: "pdfText", pageCount: 2, fileSize: 1_000,
            linkedBlobs: [.file, .thumbnail, .text], tags: [], hasDanglingReference: false)
        edit(&row)
        return row
    }

    /// The keeper K (the first of the pair) and the loser L, both of instance 1, K's token the smaller.
    static func pair(
        keeper: (inout DedupeRow) -> Void = { _ in }, loser: (inout DedupeRow) -> Void = { _ in }
    ) -> [DedupeRow] {
        [row(1, token: 1, keeper), row(2, token: 2, loser)]
    }

    /// All orders of `items`.
    static func permutations<T>(_ items: [T]) -> [[T]] {
        guard let first = items.first else { return [[]] }
        return permutations(Array(items.dropFirst())).flatMap { rest in
            (0...rest.count).map { position in
                var result = rest
                result.insert(first, at: position)
                return result
            }
        }
    }

    /// The rows in a date-free total order, in the test's own words: `instanceID`, a row with a token before one without,
    /// the token, then the key.
    static func totalOrdered(_ rows: [DedupeRow]) -> [DedupeRow] {
        rows.sorted { a, b in
            if a.instanceID != b.instanceID { return a.instanceID.uuidString < b.instanceID.uuidString }
            switch (a.tiebreaker, b.tiebreaker) {
            case (nil, nil): break
            case (_?, nil): return true
            case (nil, _?): return false
            case (let x?, let y?): if x != y { return x.uuidString < y.uuidString }
            }
            return a.key < b.key
        }
    }

    /// The keeper the plan names for `loser` among the rows of its group in `all`, whatever the dates: the first, in the total order, of
    /// the minimal rows (nothing in `rows` precedes them) that precede it. `nil` if there is none.
    static func namedKeeper(of loser: Int, in all: [DedupeRow]) -> Int? {
        guard let row = all.first(where: { $0.key == loser }) else { return nil }
        let rows = all.filter { $0.id == row.id }
        let minimal = rows.filter { candidate in
            !rows.contains { CopyOrder.precedes($0.orderCopy, candidate.orderCopy) }
        }
        return totalOrdered(minimal.filter { CopyOrder.precedes($0.orderCopy, row.orderCopy) }).first?.key
    }

    /// `rows` with `modifiedAt` set so that a row that stands earlier in the delete order was modified later (10 s per
    /// place): a reader shows every keeper over its losers, so the pair rule (4b) never fires. It does not make the
    /// plan "date-free": 4c depends on which row of an `instanceID` is shown, and another assignment can then delete a
    /// row that this one defers. What no date changes is the keeper (`namedKeeper`).
    static func keeperFirstDates(_ rows: [DedupeRow]) -> [DedupeRow] {
        let ordered = totalOrdered(rows)
        return rows.map { row in
            var copy = row
            copy.modifiedAt = epoch.addingTimeInterval(-10 * Double(ordered.firstIndex { $0.key == row.key }!))
            return copy
        }
    }

    /// Whether `survivor` holds what `gone` held, in the test's own words: the same non-empty hash; every tag and blob
    /// kind; the editor's fields equal or at the default in `gone`; the processing result when `gone` had one; the file
    /// with bytes when `gone` had a file; and the trash state, with a retention not shorter.
    static func holds(_ survivor: DedupeRow, _ gone: DedupeRow) -> Bool {
        guard !gone.contentHash.isEmpty, survivor.contentHash == gone.contentHash else { return false }
        guard gone.tags.isSubset(of: survivor.tags), gone.linkedBlobs.isSubset(of: survivor.linkedBlobs) else {
            return false
        }
        guard !gone.linkedBlobs.contains(.file) || survivor.fileSize > 0 else { return false }
        let fields =
            survivor.title == gone.title && survivor.documentDate == gone.documentDate
            && (gone.isInbox || survivor.isInbox == gone.isInbox)
            && (gone.correspondent == nil || survivor.correspondent == gone.correspondent)
            && (gone.documentType == nil || survivor.documentType == gone.documentType)
            && (gone.notes.isEmpty || survivor.notes == gone.notes)
            && (!gone.isFavorite || survivor.isFavorite)
            && (gone.deadlineDay.isEmpty || survivor.deadlineDay == gone.deadlineDay)
            && (gone.deadlineLabel.isEmpty || survivor.deadlineLabel == gone.deadlineLabel)
            && (gone.deadlineSetAt == nil || survivor.deadlineSetAt == gone.deadlineSetAt)
            && (gone.deadlineDoneAt == nil || survivor.deadlineDoneAt == gone.deadlineDoneAt)
            && (gone.deadlineDismissedDay.isEmpty || survivor.deadlineDismissedDay == gone.deadlineDismissedDay)
            && (gone.archiveSerialNumber == 0 || survivor.archiveSerialNumber == gone.archiveSerialNumber)
        guard fields else { return false }
        if !gone.textSourceRaw.isEmpty {
            guard survivor.processingStateRaw == "done", survivor.textSourceRaw == gone.textSourceRaw,
                survivor.pageCount == gone.pageCount, survivor.fileSize == gone.fileSize
            else { return false }
        }
        switch (gone.deletedAt, survivor.deletedAt) {
        case (nil, nil): return true
        case (let goneDate?, let survivorDate?): return survivorDate >= goneDate
        default: return false
        }
    }

    /// The dates of B1: fractions of a millisecond that a mirroring may round either way.
    static let awkwardDates: [Date] = [
        Date(timeIntervalSince1970: 1_794_571_200.000_2), Date(timeIntervalSince1970: 1_794_571_200.000_7),
        Date(timeIntervalSince1970: 1_794_571_200.122_999), Date(timeIntervalSince1970: 1_794_571_200.123),
        Date(timeIntervalSince1970: 1_794_571_200.9),
    ]
}

/// Records only the **first** failure of a loop, with a short message: a rule that is broken fails in thousands of
/// groups, and a log that holds every group's rows is megabytes long. Returns whether the check held.
@discardableResult
func expectOnce(
    _ holds: Bool, _ message: @autoclosure () -> String, failed: inout Bool,
    sourceLocation: SourceLocation = #_sourceLocation
) -> Bool {
    if !holds && !failed {
        failed = true
        Issue.record(Comment(rawValue: message()), sourceLocation: sourceLocation)
    }
    return holds
}
