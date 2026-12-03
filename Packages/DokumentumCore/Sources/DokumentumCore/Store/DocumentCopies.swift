import DokumentumKit
import Foundation
import SwiftData

/// **The one pick for documents sharing an `instanceID`** (a copied record; #32, part 1b-W, pklnx/dokumentum-legacy#339). Two devices that
/// import one folder make two rows with the same `id`, `instanceID` and `createdAt`; the token `tiebreaker` (V5) tells
/// them apart. Every reader and every writer that needs one row of an `instanceID` takes the row `CopyOrder.pick`
/// names (the last modified copy, the maintainer's decision), so a plan, its write and the check before the save meet
/// the same row on every device.
///
/// It does two jobs that `RowRecords.oldestFirst` (removed in pklnx/dokumentum-legacy#344) did in one. **The pick** is one row per `instanceID`. **The order
/// across different documents stays `createdAt`**, then the place in the fetch, **of the pick**: a document keeps the
/// position of its pick, and processing never runs in `instanceID` order. It is the helper for the union of rows that a
/// caller fetched (`.all` and `.trash` together included); the SQL of a fetch is never changed by it, because the order
/// is applied in memory.
public enum DocumentCopies {
    /// What `CopyOrder` reads of a row.
    static func copy(_ document: Document) -> CopyOrder.Copy {
        CopyOrder.Copy(
            instanceID: document.instanceID, modifiedAt: document.modifiedAt, tiebreaker: document.tiebreaker)
    }

    /// The row of one `instanceID` that `CopyOrder.pick` names, or `nil` for none. `documents` are the rows of one
    /// `instanceID`, in the order the fetch returned them.
    public static func pick(_ documents: [Document]) -> Document? {
        CopyOrder.pick(documents.map(copy)).map { documents[$0] }
    }

    /// All rows, grouped by `instanceID`: each group has its pick first and then the other copies in pick order (the
    /// pick is taken again from what is left, so it is the same total order); the groups are in the order of their
    /// picks, by `createdAt` and then by the place of the pick in `documents`.
    public static func ordered(_ documents: [Document]) -> [Document] {
        var groups: [UUID: [Int]] = [:]
        var firsts: [UUID] = []
        for (offset, document) in documents.enumerated() {
            if groups[document.instanceID] == nil { firsts.append(document.instanceID) }
            groups[document.instanceID, default: []].append(offset)
        }
        var ranked: [(createdAt: Date, offset: Int, rows: [Int])] = []
        for instanceID in firsts {
            var rest = groups[instanceID] ?? []
            var rows: [Int] = []
            while let index = CopyOrder.pick(rest.map { copy(documents[$0]) }) { rows.append(rest.remove(at: index)) }
            guard let first = rows.first else { continue }
            ranked.append((documents[first].createdAt, first, rows))
        }
        ranked.sort { ($0.createdAt, $0.offset) < ($1.createdAt, $1.offset) }
        return ranked.flatMap { $0.rows.map { documents[$0] } }
    }

    /// The pick of each `instanceID`, in the order of `ordered(_:)`.
    public static func picks(_ documents: [Document]) -> [Document] {
        var seen: Set<UUID> = []
        return ordered(documents).filter { seen.insert($0.instanceID).inserted }
    }

    /// One row per `instanceID` of the list rows `summaries`, the row `CopyOrder.pick` names, in the order the rows were
    /// given (pklnx/dokumentum-legacy#344, part 1b-R of #32): the list, the Spotlight reader, the search index's metadata and the intents
    /// collapse the same way, so a document keeps the position of its pick. The pick is made among **all** rows, so the
    /// helper is only for the union of `.all` and `.trash`: a trashed copy and a live copy of one document stay one row,
    /// the pick's (the list shows it in the Trash, `DocumentCopies` and the data model, "mixed trash"). Rows that share
    /// only an `id` have different `instanceID`s and all stay. Nothing is read: the rows are values, so the
    /// summaries, the mapping and the readers that follow stay one to one.
    public static func collapse(_ summaries: [DocumentSummary]) -> [DocumentSummary] {
        // Most documents have one row: only the groups with copies are looked at.
        var firsts: [UUID: Int] = [:]
        var copies: [UUID: [Int]] = [:]
        for (offset, summary) in summaries.enumerated() {
            if let first = firsts[summary.instanceID] {
                copies[summary.instanceID, default: [first]].append(offset)
            } else {
                firsts[summary.instanceID] = offset
            }
        }
        guard !copies.isEmpty else { return summaries }
        var dropped: Set<Int> = []
        for rows in copies.values {
            let candidates = rows.map { row in
                CopyOrder.Copy(
                    instanceID: summaries[row].instanceID, modifiedAt: summaries[row].modifiedAt,
                    tiebreaker: summaries[row].tiebreaker)
            }
            guard let index = CopyOrder.pick(candidates) else { continue }
            dropped.formUnion(rows.enumerated().filter { $0.offset != index }.map(\.element))
        }
        return summaries.enumerated().filter { !dropped.contains($0.offset) }.map(\.element)
    }

    /// The latest `modifiedAt` among `documents`, the rows of one `instanceID`; `nil` for a document without copies
    /// (fewer than two rows), which the clock rule treats as before (`CopyDates.writeDate`).
    public static func latestModifiedAt(_ documents: [Document]) -> Date? {
        documents.count > 1 ? documents.map(\.modifiedAt).max() : nil
    }

    /// Every `Document` row of these `instanceID`s: no blob and no relationship prefetch, in groups of at most
    /// `groupSize` ids. The scans' second fetch, which `ProcessingSQLTests` allows: it reads `Document` rows only.
    static func fetchAll(_ instanceIDs: some Collection<UUID>, in context: ModelContext) throws -> [Document] {
        let ids = Array(instanceIDs)
        var rows: [Document] = []
        for start in stride(from: 0, to: ids.count, by: groupSize) {
            let group = Array(ids[start..<min(start + groupSize, ids.count)])
            rows += try context.fetch(
                FetchDescriptor<Document>(predicate: #Predicate { group.contains($0.instanceID) }))
        }
        return rows
    }

    static let groupSize = 500
}
