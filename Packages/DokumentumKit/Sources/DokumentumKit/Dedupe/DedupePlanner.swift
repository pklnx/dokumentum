import Foundation

/// What `DedupePlanner` decided: the plan and what it left alone.
public struct DedupeOutcome<Key: Hashable & Comparable & Sendable>: Hashable, Sendable {
    public var plan: DedupePlan<Key>
    /// The `id`s of the groups that were left alone, by reason.
    public var deferrals: [DedupeDeferral: Set<UUID>]

    public var counts: DedupeCounts { DedupeCounts(deferrals) }
}

/// The pure part of the dedupe (#32, part 2, pklnx/dokumentum-legacy#336): which row of a group of copies may be deleted. Copies are rows
/// that share an `id`. **A row is deleted only if a row that precedes it exists in this device's view and that row
/// already holds everything the deleted row holds.** Nothing is written to the keeper, no blob moves, no `modifiedAt`
/// changes. **Dates never change which row is the keeper, and they may decide whether a pair is deferred** (B1): the
/// order is `CopyOrder.precedes` (`instanceID`, then the token), the keeper is named by it, and the conditions compare
/// values. `modifiedAt` (through `CopyOrder.pick`, conditions 4b and 4c), `deletedAt`, `documentDate` and the deadline
/// dates are compared, and only to decide whether a pair is deferred.
///
/// **The keeper (B9).** For a row L, the rows of the view that precede L are the candidates, and the keeper is a
/// **minimal** one among them: a row that nothing in the view precedes. A minimal row is never deleted by any plan, so
/// a chain m ≺ K ≺ L cannot make one plan delete K with keeper K's own predecessor and L with keeper K: both name m.
/// Where the minimal rows before L are tied (two `nil` tokens or equal tokens of a smaller `instanceID`, or a `nil` and
/// a token of it), L must pass **every condition against every one of them**, and the group is deferred as tied if it
/// does not. The keeper named in the operation is then the first of the tied rows in `totalOrder`.
///
/// **Order independence.** `CopyOrder.precedes` is a partial order and is never passed to `sort` or `min`. Where an
/// order is needed (the keeper's name, the order of the operations, the groups) the planner sorts by `totalOrder`: a
/// date-free total key, `instanceID`, then a row with a token before one without, then the token, then `Key`. So the
/// plan is the same for every permutation of the input. **Which rows are deleted depends on neither the input order nor
/// the `Key`**; among tied keepers, the `Key` names the keeper in the operation.
///
/// **The conditions (a loser L against a keeper K), in the order of the table.** Otherwise the group is deferred, and
/// counted under the reason in brackets.
/// 1. `contentHash` is equal and non-empty on both, and `originalFileName` and `sourceRaw` are equal [inconsistent].
///    The importer sets both once and `ArchiveImporter` copies them, so copies of one import always agree; a pair that
///    differs came from two imports, and deleting the loser would lose its name or source (the maintainer's decision
///    of 2026-11-22 on #38, question 2). `==` compares `String`s by canonical equivalence, so an NFC and an NFD form
///    of one name count as equal and the pair is not deferred as `inconsistent`; the delete loses only the loser's
///    byte form of the name. The fingerprint writes bytes, so it still differs on the two forms and the settle
///    restarts on the change.
/// 2. Both rows are complete (`DedupeSnapshot.isComplete`), K links every blob kind L links, and **L's processing
///    result is on K** (B10): L has no text source, or K is `done` with the same `textSourceRaw`, `pageCount` and
///    `fileSize` [incomplete]. Processing writes `pageCount`, `textSourceRaw` and, with a text layer, `fileSize` and
///    the PDF, while `contentHash` is of the original bytes, so a processed L against a K that is not would take the
///    only OCR text with it.
/// 3. L's tags are a subset of K's, by `instanceID` [lossy].
/// 4. The user's fields are equal, or L is at the model default: `title` and `documentDate` must be equal; for the
///    others `""`, `nil`, `false`, `0`, or `isInbox == true` is the default [conflict].
///    4b. **The copy that is shown is protected** (the maintainer's rule on B1): if a reader may show L over K
///    (`CopyOrder.pick`: the copy edited last) and L differs from K in any user field or in its tags, the pair is
///    deferred [conflict]. L at the default, or with a subset of K's tags, would otherwise go, and a value the user
///    removed on L (a tag, the notes, the favorite, the serial number) would come back from K. If K is the copy that is
///    shown, L may go as before. This condition reads `modifiedAt`, and only to defer: the keeper, the order and the
///    other conditions do not read it.
///    4c. **What a reader may show does not change** (`whatAReaderMayShowIsUnchanged`), judged against the whole
///    plan, after the others [conflict]. See below.
/// 5. The same trash state: both live, or both trashed with K's `deletedAt` not earlier than L's, so a dedupe never
///    shortens a retention [trash]. A mixed pair is deferred. Residual (N21): with the keeper trashed and a hidden
///    live copy, the document comes back when the purge deletes the keeper.
/// 6. L is not being processed [processing].
/// 7. L has no reference to a tombstone or to a missing target [lossy].
///
/// **4c, the reader's view.** A reader shows one row per `instanceID` (`CopyOrder.pick` among its rows; where rows tie,
/// any of them may be shown) and lists every `instanceID`. **What a reader shows of a row** (`DedupeSnapshot.showsWhatItShows`) is its
/// user fields and tags, whether it is in the Trash and how long it stays there, and its bytes: another row shows what
/// L shows if those fields and tags are equal, both are live or both trashed with the other's `deletedAt` not earlier
/// (its retention is not shorter), and the `contentHash` is the same. If L may be the row shown for its `instanceID`,
/// L may go only if three kinds of rows show what L shows: **every row of its `instanceID` that the plan
/// leaves**, **every keeper before L**, and **every row that may be shown for the keepers' `instanceID` after the
/// plan**, whether or not a row of L's own `instanceID` stays. That last row can be another than K: a sibling of K
/// edited later is shown for it. Without 4c, deleting L would bring a differing row of its `instanceID` to the front,
/// or remove its entry while the entry that stays shows other data. Comparing with the keepers' shown rows always, not
/// only when L's entry goes, keeps two devices apart when a sibling of L stays on one device only because it is still
/// downloading or processing there (the second review of #32). Comparing with the siblings that stay, not with
/// every sibling of the view, keeps I7: a sibling that the same plan deletes does not hold L back for a second run (the
/// first review of #32). **If L is trashed, every trashed row of the keepers' `instanceID` that the plan leaves was
/// trashed no earlier than L** (pklnx/dokumentum-legacy#388): the union of two plans can delete the rows shown there, and a reader then shows
/// another row of that `instanceID`, so the trash date must hold for each of them, not only for the rows shown now.
/// 4c only ever defers, and never changes the keeper.
///
/// **4c against the whole plan.** Two deletes may each leave a row of an `instanceID` and together leave none, so 4c is
/// judged on the rows the plan leaves, not pair by pair. The planner first judges every loser by the other conditions.
/// Then every delete that fails 4c against the rows the remaining deletes leave is deferred, **all failures of a round
/// at once**, and the rest is judged again, until no delete fails. The re-check is needed: a deferred row stays, and
/// may differ from a shown sibling that passed while it counted as gone. The rounds end: each one defers at least one
/// delete. Deferring every failure at once is a choice, not a safety need: a round then reads only the set of deletes,
/// never an order among them, so which rows go does not depend on the `Key`. Deferring only the first failure (in
/// `totalOrder`) would need that order and passes the same oracles; it deleted one row more in 40,000 random groups.
public enum DedupePlanner {
    public static func plan<Key: Hashable & Comparable & Sendable>(
        _ rows: [DedupeSnapshot<Key>]
    ) -> DedupeOutcome<Key> {
        var operations: [DedupeOperation<Key>] = []
        var deferrals: [DedupeDeferral: Set<UUID>] = [:]
        let groups = Dictionary(grouping: rows, by: \.id)
        for id in groups.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            let group = groups[id, default: []].sorted(by: totalOrder)
            guard group.count > 1 else { continue }
            // The minimal rows of the view: nothing in it precedes them. Never deleted.
            let minimal = group.filter { row in !group.contains { $0.precedes(row) } }
            // Two minimal rows cannot be told apart, so this run cannot reduce the group to one row, whether or not it
            // deletes from it: count the tie in the same run, not in the next one that finds nothing else to say.
            if minimal.count > 1 { deferrals[.tied, default: []].insert(id) }
            // Nothing precedes anything: no row can be named keeper.
            guard minimal.count < group.count else { continue }
            // Every loser against every keeper before it, by every condition but 4c.
            var deletes: [(loser: DedupeSnapshot<Key>, keepers: [DedupeSnapshot<Key>])] = []
            for loser in group where !minimal.contains(where: { $0.key == loser.key }) {
                let before = minimal.filter { $0.precedes(loser) }
                let failures = before.compactMap { DedupeConditions.firstFailure(loser: loser, keeper: $0) }
                if let first = failures.first {
                    deferrals[before.count > 1 ? .tied : first, default: []].insert(id)
                } else if !before.isEmpty {
                    deletes.append((loser, before))
                }
            }
            // 4c against the rows the plan leaves: defer every failing delete of a round at once, then judge again.
            while true {
                let leaving = Set(deletes.map(\.loser.key))
                let staying = group.filter { !leaving.contains($0.key) }
                let failing = Set(
                    deletes.filter {
                        !DedupeConditions.whatAReaderMayShowIsUnchanged(
                            deleting: $0.loser, keepers: $0.keepers, view: group, staying: staying)
                    }.map(\.loser.key))
                guard !failing.isEmpty else { break }
                deletes.removeAll { failing.contains($0.loser.key) }
                deferrals[.conflict, default: []].insert(id)
            }
            // `group` is in `totalOrder`, and so are `deletes` and each `keepers`: the first keeper is named.
            operations += deletes.compactMap { delete in
                delete.keepers.first.map { .delete(loser: delete.loser.key, keeper: $0.key) }
            }
        }
        return DedupeOutcome(plan: DedupePlan(operations), deferrals: deferrals)
    }

    /// A strict total order, free of dates: `instanceID`, then a row with a token before one without, then the token,
    /// then `Key`. Safe to sort by (unlike `CopyOrder.precedes`).
    static func totalOrder<Key>(_ a: DedupeSnapshot<Key>, _ b: DedupeSnapshot<Key>) -> Bool {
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

/// The conditions of the table: one loser against one keeper, and 4c against the plan.
enum DedupeConditions {
    /// The first condition but 4c that fails, in the order of the table; `nil` if the loser may go as far as the pair
    /// goes. 4c is `whatAReaderMayShowIsUnchanged`, judged on the whole plan.
    static func firstFailure<Key>(loser: DedupeSnapshot<Key>, keeper: DedupeSnapshot<Key>) -> DedupeDeferral? {
        guard !loser.contentHash.isEmpty, loser.contentHash == keeper.contentHash,
            loser.originalFileName == keeper.originalFileName, loser.sourceRaw == keeper.sourceRaw
        else { return .inconsistent }
        guard loser.isComplete, keeper.isComplete, loser.linkedBlobs.isSubset(of: keeper.linkedBlobs),
            processingResultIsOnKeeper(loser: loser, keeper: keeper)
        else { return .incomplete }
        guard loser.tags.isSubset(of: keeper.tags) else { return .lossy }
        guard userFieldsAreEqualOrDefault(loser: loser, keeper: keeper) else { return .conflict }
        guard !(loser.mayBeShownOver(keeper) && differ(loser: loser, keeper: keeper)) else { return .conflict }
        guard sameTrashState(loser: loser, keeper: keeper) else { return .trash }
        guard !loser.isBeingProcessed else { return .processing }
        guard !loser.hasDanglingReference else { return .lossy }
        return nil
    }

    /// B10: L has no text source, or K is `done` with the same `textSourceRaw`, `pageCount` and `fileSize`.
    static func processingResultIsOnKeeper<Key>(loser: DedupeSnapshot<Key>, keeper: DedupeSnapshot<Key>) -> Bool {
        loser.textSourceRaw.isEmpty
            || (ProcessingState(storedValue: keeper.processingStateRaw) == .done
                && keeper.textSourceRaw == loser.textSourceRaw && keeper.pageCount == loser.pageCount
                && keeper.fileSize == loser.fileSize)
    }

    /// `title` and `documentDate` equal; every other field of the editor's write set equal or at its default in L.
    static func userFieldsAreEqualOrDefault<Key>(loser: DedupeSnapshot<Key>, keeper: DedupeSnapshot<Key>) -> Bool {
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

    /// 4c: deleting L leaves what a reader may show unchanged. A reader shows one row per `instanceID` and lists every
    /// `instanceID`. If L may be the row shown for its `instanceID` in `view` (no other row of it reads strictly before
    /// L; a tie counts), L may go only if every row of that `instanceID` in `staying` (the rows the plan leaves), every
    /// one of its `keepers`, and every row of `staying` that may be shown for a keeper's `instanceID` show what L shows
    /// (`showsWhatItShows`). Otherwise what the user removed on L would come back from that row, the document would move
    /// into or out of the Trash, leave it sooner, or show other bytes. Only ever a deferral.
    ///
    /// **The trash clause of the keepers' `instanceID`** (pklnx/dokumentum-legacy#388): if L is trashed, every trashed row of a keeper's
    /// `instanceID` in `staying` was trashed no earlier than L, whether or not a reader may show it now. The clause
    /// above bounds only the rows shown after this plan. The union of two plans (two devices, or an old and a new
    /// build) can delete the rows shown for the keepers' `instanceID` too, and a reader then shows another row of it
    /// that this plan leaves (case (b) of the argument in `sync-repair.md`, "A rule for every planner change after
    /// 3e"). User data, tags, bytes and the trash state chain through the clauses of both plans; the trash date does
    /// not, because "not earlier" does not chain. This clause bounds every row the union can show there.
    static func whatAReaderMayShowIsUnchanged<Key>(
        deleting loser: DedupeSnapshot<Key>, keepers: [DedupeSnapshot<Key>], view: [DedupeSnapshot<Key>],
        staying: [DedupeSnapshot<Key>]
    ) -> Bool {
        let instance = view.filter { $0.instanceID == loser.instanceID }
        guard loser.mayBeShown(among: instance) else { return true }
        var mustHoldTheSame = staying.filter { $0.instanceID == loser.instanceID } + keepers
        for keeper in keepers {
            let keepersInstance = staying.filter { $0.instanceID == keeper.instanceID }
            mustHoldTheSame += keepersInstance.filter { $0.mayBeShown(among: keepersInstance) }
            if let trashedAt = loser.deletedAt,
                keepersInstance.contains(where: { $0.deletedAt.map { $0 < trashedAt } ?? false })
            {
                return false
            }
        }
        return mustHoldTheSame.allSatisfy { $0.showsWhatItShows(loser) }
    }

    /// Whether L differs from K in a user field or in its tags (4b). Any difference counts, also K holding more: the
    /// user may have removed it on L. 4b needs no more of what a reader shows: conditions 1 and 5 already require K's
    /// bytes, trash state and a retention not shorter.
    static func differ<Key>(loser: DedupeSnapshot<Key>, keeper: DedupeSnapshot<Key>) -> Bool {
        loser.tags != keeper.tags || loser.title != keeper.title || loser.documentDate != keeper.documentDate
            || loser.isInbox != keeper.isInbox || loser.correspondent != keeper.correspondent
            || loser.documentType != keeper.documentType || loser.notes != keeper.notes
            || loser.isFavorite != keeper.isFavorite || loser.deadlineDay != keeper.deadlineDay
            || loser.deadlineLabel != keeper.deadlineLabel || loser.deadlineSetAt != keeper.deadlineSetAt
            || loser.deadlineDoneAt != keeper.deadlineDoneAt
            || loser.deadlineDismissedDay != keeper.deadlineDismissedDay
            || loser.archiveSerialNumber != keeper.archiveSerialNumber
    }

    /// Both live, or both trashed with K's `deletedAt` not earlier than L's.
    static func sameTrashState<Key>(loser: DedupeSnapshot<Key>, keeper: DedupeSnapshot<Key>) -> Bool {
        switch (loser.deletedAt, keeper.deletedAt) {
        case (nil, nil): true
        case (let loserDate?, let keeperDate?): keeperDate >= loserDate
        default: false
        }
    }
}
