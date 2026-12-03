import DokumentumKit
import Foundation

/// **A frozen copy of the dedupe planner's rule before pklnx/dokumentum-legacy#388** (pklnx/dokumentum-legacy#388), before the trash clause of the keepers'
/// `instanceID` was added to 4c. It is the previous rule of that change under the rule for planner changes
/// (`sync-repair.md`, "A rule for every planner change after 3e"): on every view, the union of its plan and the live
/// plan must change nothing a reader may show and delete no keeper (`DedupePlannerChangeTests`). It differs from
/// `DedupeFrozenRule337` only in condition 1, which compares `originalFileName` and `sourceRaw` (the maintainer's
/// decision of 2026-11-22 on #38, question 2). **Never edit it.** A later planner change adds a frozen copy of the
/// rule it replaces.
///
/// Like the #38 copy, it reads only Kit's public API (the snapshot's fields, `CopyOrder.precedes` and
/// `CopyOrder.pick`, `ProcessingState`), so a later change of the planner's helpers does not change it. It returns the
/// plan only.
enum DedupeFrozenRule388 {
    typealias Row<Key: Hashable & Comparable & Sendable> = DedupeSnapshot<Key>

    static func plan<Key: Hashable & Comparable & Sendable>(_ rows: [Row<Key>]) -> DedupePlan<Key> {
        var operations: [DedupeOperation<Key>] = []
        let groups = Dictionary(grouping: rows, by: \.id)
        for id in groups.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            let group = groups[id, default: []].sorted(by: totalOrder)
            guard group.count > 1 else { continue }
            let minimal = group.filter { row in !group.contains { precedes($0, row) } }
            guard minimal.count < group.count else { continue }
            var deletes: [(loser: Row<Key>, keepers: [Row<Key>])] = []
            for loser in group where !minimal.contains(where: { $0.key == loser.key }) {
                let before = minimal.filter { precedes($0, loser) }
                let fails = before.contains { firstFailure(loser: loser, keeper: $0) }
                if !fails && !before.isEmpty { deletes.append((loser, before)) }
            }
            while true {
                let leaving = Set(deletes.map(\.loser.key))
                let staying = group.filter { !leaving.contains($0.key) }
                let failing = Set(
                    deletes.filter {
                        !whatAReaderMayShowIsUnchanged(
                            deleting: $0.loser, keepers: $0.keepers, view: group, staying: staying)
                    }.map(\.loser.key))
                guard !failing.isEmpty else { break }
                deletes.removeAll { failing.contains($0.loser.key) }
            }
            operations += deletes.compactMap { delete in
                delete.keepers.first.map { .delete(loser: delete.loser.key, keeper: $0.key) }
            }
        }
        return DedupePlan(operations)
    }

    static func totalOrder<Key>(_ a: Row<Key>, _ b: Row<Key>) -> Bool {
        if a.instanceID != b.instanceID { return a.instanceID.uuidString < b.instanceID.uuidString }
        switch (a.tiebreaker, b.tiebreaker) {
        case (nil, nil): break
        case (_?, nil): return true
        case (nil, _?): return false
        case (let x?, let y?): if x != y { return x.uuidString < y.uuidString }
        }
        return a.key < b.key
    }

    static func precedes<Key>(_ a: Row<Key>, _ b: Row<Key>) -> Bool {
        CopyOrder.precedes(a.orderCopy, b.orderCopy)
    }

    static func readCopy<Key>(_ row: Row<Key>) -> CopyOrder.Copy {
        CopyOrder.Copy(instanceID: row.instanceID, modifiedAt: row.modifiedAt, tiebreaker: row.tiebreaker)
    }

    /// Whether any condition but 4c fails (the pklnx/dokumentum-legacy#388 rule named the first; only "any" matters for the plan).
    static func firstFailure<Key>(loser: Row<Key>, keeper: Row<Key>) -> Bool {
        guard !loser.contentHash.isEmpty, loser.contentHash == keeper.contentHash,
            loser.originalFileName == keeper.originalFileName, loser.sourceRaw == keeper.sourceRaw
        else { return true }
        guard isComplete(loser), isComplete(keeper), loser.linkedBlobs.isSubset(of: keeper.linkedBlobs),
            processingResultIsOnKeeper(loser: loser, keeper: keeper)
        else { return true }
        guard loser.tags.isSubset(of: keeper.tags) else { return true }
        guard userFieldsAreEqualOrDefault(loser: loser, keeper: keeper) else { return true }
        let shownOver = CopyOrder.pick([readCopy(loser), readCopy(keeper)]) != 1
        guard !(shownOver && differ(loser: loser, keeper: keeper)) else { return true }
        guard sameTrashState(loser: loser, keeper: keeper) else { return true }
        let state = ProcessingState(storedValue: loser.processingStateRaw)
        guard state != .processing, state != .unknown else { return true }
        return loser.hasDanglingReference
    }

    static func isComplete<Key>(_ row: Row<Key>) -> Bool {
        row.linkedBlobs.contains(.file) && row.fileSize > 0
            && (row.textSourceRaw.isEmpty || row.linkedBlobs.contains(.text))
    }

    static func processingResultIsOnKeeper<Key>(loser: Row<Key>, keeper: Row<Key>) -> Bool {
        loser.textSourceRaw.isEmpty
            || (ProcessingState(storedValue: keeper.processingStateRaw) == .done
                && keeper.textSourceRaw == loser.textSourceRaw && keeper.pageCount == loser.pageCount
                && keeper.fileSize == loser.fileSize)
    }

    static func userFieldsAreEqualOrDefault<Key>(loser: Row<Key>, keeper: Row<Key>) -> Bool {
        loser.title == keeper.title && loser.documentDate == keeper.documentDate
            && (loser.isInbox || keeper.isInbox == loser.isInbox)
            && (loser.correspondent == nil || loser.correspondent == keeper.correspondent)
            && (loser.documentType == nil || loser.documentType == keeper.documentType)
            && (loser.notes.isEmpty || loser.notes == keeper.notes)
            && (!loser.isFavorite || keeper.isFavorite)
            && (loser.deadlineDay.isEmpty || loser.deadlineDay == keeper.deadlineDay)
            && (loser.deadlineLabel.isEmpty || loser.deadlineLabel == keeper.deadlineLabel)
            && (loser.deadlineSetAt == nil || loser.deadlineSetAt == keeper.deadlineSetAt)
            && (loser.deadlineDoneAt == nil || loser.deadlineDoneAt == keeper.deadlineDoneAt)
            && (loser.deadlineDismissedDay.isEmpty || loser.deadlineDismissedDay == keeper.deadlineDismissedDay)
            && (loser.archiveSerialNumber == 0 || loser.archiveSerialNumber == keeper.archiveSerialNumber)
    }

    static func whatAReaderMayShowIsUnchanged<Key>(
        deleting loser: Row<Key>, keepers: [Row<Key>], view: [Row<Key>], staying: [Row<Key>]
    ) -> Bool {
        func mayBeShown(_ row: Row<Key>, among rows: [Row<Key>]) -> Bool {
            CopyOrder.pick([readCopy(row)] + rows.filter { $0.key != row.key }.map(readCopy)) == 0
        }
        let instance = view.filter { $0.instanceID == loser.instanceID }
        guard mayBeShown(loser, among: instance) else { return true }
        var mustHoldTheSame = staying.filter { $0.instanceID == loser.instanceID } + keepers
        for keeper in keepers {
            let shownFor = staying.filter { $0.instanceID == keeper.instanceID }
            mustHoldTheSame += shownFor.filter { mayBeShown($0, among: shownFor) }
        }
        return mustHoldTheSame.allSatisfy { other in
            !differ(loser: loser, keeper: other) && other.contentHash == loser.contentHash
                && sameTrashState(loser: loser, keeper: other)
        }
    }

    static func differ<Key>(loser: Row<Key>, keeper: Row<Key>) -> Bool {
        loser.tags != keeper.tags || loser.title != keeper.title || loser.documentDate != keeper.documentDate
            || loser.isInbox != keeper.isInbox || loser.correspondent != keeper.correspondent
            || loser.documentType != keeper.documentType || loser.notes != keeper.notes
            || loser.isFavorite != keeper.isFavorite || loser.deadlineDay != keeper.deadlineDay
            || loser.deadlineLabel != keeper.deadlineLabel || loser.deadlineSetAt != keeper.deadlineSetAt
            || loser.deadlineDoneAt != keeper.deadlineDoneAt
            || loser.deadlineDismissedDay != keeper.deadlineDismissedDay
            || loser.archiveSerialNumber != keeper.archiveSerialNumber
    }

    static func sameTrashState<Key>(loser: Row<Key>, keeper: Row<Key>) -> Bool {
        switch (loser.deletedAt, keeper.deletedAt) {
        case (nil, nil): true
        case (let loserDate?, let keeperDate?): keeperDate >= loserDate
        default: false
        }
    }
}
