import Foundation

/// One broken invariant of the dedupe, with what broke it.
public struct DedupeInvariantViolation: Hashable, Sendable, CustomStringConvertible {
    public enum Invariant: String, Hashable, Sendable, CaseIterable {
        case d1, d2, d3, d4, d5
    }

    public var invariant: Invariant
    public var detail: String

    public init(_ invariant: Invariant, _ detail: String) {
        self.invariant = invariant
        self.detail = detail
    }

    public var description: String { "\(invariant.rawValue.uppercased()): \(detail)" }
}

/// The invariants of the dedupe (#32, part 2, pklnx/dokumentum-legacy#336) that can be read from a before state, a plan and an after state.
/// `RepairInvariants` I1 compares `instanceID` sets and cannot see a copy's delete (copies share one), so
/// `CheckedRepair` checks the dedupe apart, with this (part 3, #38). A pure function, **independent of the
/// planner's conditions**: it shares with the planner the rows, the two orders of `CopyOrder` (`precedes`, through
/// `DedupeSnapshot.precedes`, for the delete side; `pick` for what a reader shows), and `DedupePlanner.totalOrder`,
/// which it uses only to sort the rows it reports on, so the report reads the same for every input order. It restates
/// every condition in its own words, "complete", "being processed" and what a reader shows included, so a mistake in
/// one is caught by the other. The "deleted rows" are the rows of `before` that are absent from `after`.
///
/// - **D1.** Every deleted row has an operation, its keeper is in the same group, precedes it, was there before
///   and is present after.
/// - **D2.** A minimal row of the group (one that no row of `before` precedes) is never deleted, and a keeper is
///   always a minimal row.
/// - **D3.** Nothing outside the named groups changes (no row deleted, appeared or changed), and no keeper, and no
///   other surviving row, changes.
/// - **D4.** No deleted row held a tag, a blob kind or a non-default field that a keeper lacked, another
///   `originalFileName` or `sourceRaw` than a keeper's, or a processing result that a keeper lacked. **And no deleted
///   row was the copy a reader shows over its keeper while differing from it** in a user field or in its tags
///   (`CopyOrder.pick`, the copy edited last; a tie counts as shown): what the user removed on that copy would come
///   back from the keeper. **Shown per `instanceID`:** a reader shows one row per `instanceID` and lists every one. If
///   a deleted row may have been the row shown for its `instanceID`, every row of that `instanceID` that is left in
///   `after` must hold the same user fields and tags, **and so must every keeper it was judged against** (every minimal
///   row that precedes it) **and every row a reader may show in `after` for that keeper's `instanceID`**, whether or
///   not a row of its own `instanceID` is left. "Hold the same" is what a reader shows: the user fields and tags, the
///   trash state, a trash date not earlier, and the `contentHash`. **And if that deleted row was trashed, no row of the
///   keeper's `instanceID` that is left in `after` was trashed earlier**, whether a reader shows it or not: another
///   plan (another device, another build) may delete the rows shown there, and a reader then shows one of the others
///   (pklnx/dokumentum-legacy#388). **And what a reader may show, before and after the
///   whole plan:** for every `instanceID` that lost a row, each row a reader may show for it after held what a row it
///   may have shown before held; and where no row of it is left, each row a reader may show after for its keepers'
///   `instanceID` holds what every row it may have shown before held.
/// - **D5.** No row was deleted while it was, against a minimal row that precedes it, in a deferral state: inconsistent
///   (another hash, file name or source), incomplete, conflict, trash, processing, a dangling reference, or tied
///   (judged against **every** minimal row that precedes the deleted row). The state is the **row's**, not the group's:
///   a group may lose one row while another of its rows is deferred, and that is safe, because each deleted row is
///   judged by itself against the minimal rows before it, and a minimal row is never deleted.
///
/// `before` is the view the plan was made on: the "minimal" rows are those of that view.
public enum DedupeInvariants {
    public static func violations<Key: Hashable & Comparable & Sendable>(
        before: [DedupeSnapshot<Key>],
        plan: DedupePlan<Key>,
        after: [DedupeSnapshot<Key>]
    ) -> [DedupeInvariantViolation] {
        var found: [DedupeInvariantViolation] = []
        let beforeByKey = Dictionary(before.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let afterByKey = Dictionary(after.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let operationByLoser = Dictionary(
            plan.operations.map { ($0.loser, $0) }, uniquingKeysWith: { first, _ in first })
        let named = Set(plan.operations.compactMap { beforeByKey[$0.loser]?.id })
        let keepers = Set(plan.operations.map(\.keeper))

        let removed = before.filter { afterByKey[$0.key] == nil }.sorted(by: DedupePlanner.totalOrder)
        var keepersOf: [Key: [DedupeSnapshot<Key>]] = [:]
        for row in removed {
            let group = before.filter { $0.id == row.id }
            let predecessors = group.filter { $0.precedes(row) }
            if predecessors.isEmpty {
                found.append(.init(.d2, "\(row.key) is a minimal row of its group and was deleted"))
            }
            guard let operation = operationByLoser[row.key] else {
                found.append(.init(.d1, "\(row.key) was deleted without an operation naming a keeper"))
                if !named.contains(row.id) {
                    found.append(.init(.d3, "\(row.key) was deleted outside the named groups"))
                }
                continue
            }
            found += keeperViolations(row, operation: operation, group: group, before: beforeByKey, after: afterByKey)
            // The rows that tie as keepers are every minimal row before the loser; the named one is among them.
            var against = predecessors.filter { candidate in !group.contains { $0.precedes(candidate) } }
            if let keeper = beforeByKey[operation.keeper], keeper.id == row.id,
                !against.contains(where: { $0.key == keeper.key })
            {
                against.append(keeper)
            }
            keepersOf[row.key] = against
            for keeper in against.sorted(by: DedupePlanner.totalOrder) {
                found += loss(of: row, against: keeper)
                found += shownCopyLoss(of: row, against: keeper)
                found += shownRowOfInstanceLoss(
                    of: row, group: group, left: after.filter { $0.id == row.id }, against: keeper)
                found += deferralStates(of: row, against: keeper, tied: against.count > 1)
            }
        }
        found += readerViewLoss(before: before, after: after, removed: removed, keepersOf: keepersOf)

        for row in after {
            guard let old = beforeByKey[row.key] else {
                found.append(.init(.d3, "\(row.key) appeared"))
                continue
            }
            guard old != row else { continue }
            if keepers.contains(row.key) {
                found.append(.init(.d3, "keeper \(row.key) changed"))
            } else if named.contains(row.id) {
                found.append(.init(.d3, "\(row.key) changed in a named group"))
            } else {
                found.append(.init(.d3, "\(row.key) changed outside the named groups"))
            }
        }
        for row in removed where operationByLoser[row.key] != nil && !named.contains(row.id) {
            found.append(.init(.d3, "\(row.key) was deleted outside the named groups"))
        }
        return found
    }

    // MARK: D1 and D2

    private static func keeperViolations<Key>(
        _ loser: DedupeSnapshot<Key>, operation: DedupeOperation<Key>, group: [DedupeSnapshot<Key>],
        before: [Key: DedupeSnapshot<Key>], after: [Key: DedupeSnapshot<Key>]
    ) -> [DedupeInvariantViolation] {
        guard let keeper = before[operation.keeper], keeper.id == loser.id else {
            return [.init(.d1, "the keeper of \(loser.key) is not a row of its group")]
        }
        var found: [DedupeInvariantViolation] = []
        if !keeper.precedes(loser) {
            found.append(.init(.d1, "the keeper \(keeper.key) does not precede \(loser.key)"))
        }
        if after[keeper.key] == nil {
            found.append(.init(.d1, "the keeper \(keeper.key) of \(loser.key) is not present after"))
        }
        if group.contains(where: { $0.precedes(keeper) }) {
            found.append(.init(.d2, "the keeper \(keeper.key) of \(loser.key) is not a minimal row"))
        }
        return found
    }

    // MARK: D4

    private static func loss<Key>(of loser: DedupeSnapshot<Key>, against keeper: DedupeSnapshot<Key>)
        -> [DedupeInvariantViolation]
    {
        var lost: [String] = []
        if !loser.tags.isSubset(of: keeper.tags) { lost.append("a tag") }
        if !loser.linkedBlobs.isSubset(of: keeper.linkedBlobs) { lost.append("a blob kind") }
        lost += lostFields(of: loser, against: keeper)
        if !loser.textSourceRaw.isEmpty,
            !(keeper.processingStateRaw == "done" && keeper.textSourceRaw == loser.textSourceRaw
                && keeper.pageCount == loser.pageCount && keeper.fileSize == loser.fileSize)
        {
            lost.append("a processing result")
        }
        return lost.map { .init(.d4, "\(loser.key) held \($0) that \(keeper.key) lacks") }
    }

    /// The reader's order, in its own words: of the two copies the later `modifiedAt` is shown, by `CopyOrder.pick`.
    /// With the loser listed first, the keeper is shown over it only if `pick` puts it strictly first (index 1).
    private static func shownCopyLoss<Key>(of loser: DedupeSnapshot<Key>, against keeper: DedupeSnapshot<Key>)
        -> [DedupeInvariantViolation]
    {
        let copies = [loser, keeper].map {
            CopyOrder.Copy(instanceID: $0.instanceID, modifiedAt: $0.modifiedAt, tiebreaker: $0.tiebreaker)
        }
        guard CopyOrder.pick(copies) != 1 else { return [] }
        return differingFields(loser, keeper).map {
            .init(.d4, "\(loser.key) was the copy shown over \(keeper.key) and differs from it in \($0)")
        }
    }

    /// A reader shows one row per `instanceID`, the first by `CopyOrder.pick`, and lists every `instanceID`. With the
    /// deleted row listed first, `pick` returns 0 if it may be the row shown for its `instanceID` in `group` (the rows
    /// before; a tie counts). Then three kinds of rows must hold what it held: every row of its `instanceID` that is
    /// `left` after the plan, the keeper it was judged against, and every row a reader may show in `left` for the
    /// keeper's `instanceID`. Otherwise what the user removed on it comes back from another row, on this device or, once
    /// another device deletes a sibling that stays here, on both. And if it was trashed, no row of the keeper's
    /// `instanceID` that is `left` was trashed earlier, shown or not: once another plan deletes the rows shown there, a
    /// reader shows one of the others, and the entry would leave the Trash sooner (pklnx/dokumentum-legacy#388).
    private static func shownRowOfInstanceLoss<Key>(
        of loser: DedupeSnapshot<Key>, group: [DedupeSnapshot<Key>], left: [DedupeSnapshot<Key>],
        against keeper: DedupeSnapshot<Key>
    ) -> [DedupeInvariantViolation] {
        func copies(_ rows: [DedupeSnapshot<Key>]) -> [CopyOrder.Copy] {
            rows.map { CopyOrder.Copy(instanceID: $0.instanceID, modifiedAt: $0.modifiedAt, tiebreaker: $0.tiebreaker) }
        }
        let siblings = group.filter { $0.instanceID == loser.instanceID && $0.key != loser.key }
        guard CopyOrder.pick(copies([loser] + siblings)) == 0 else { return [] }
        let keeperRows = left.filter { $0.instanceID == keeper.instanceID }
        let shownForKeeper = keeperRows.filter { row in
            CopyOrder.pick(copies([row] + keeperRows.filter { $0.key != row.key })) == 0
        }
        var others: [DedupeSnapshot<Key>] = []
        for row in left.filter({ $0.instanceID == loser.instanceID }) + [keeper] + shownForKeeper
        where !others.contains(where: { $0.key == row.key }) && row.key != loser.key {
            others.append(row)
        }
        var found = others.flatMap { other in
            differingFields(loser, other).map {
                DedupeInvariantViolation(
                    .d4, "\(loser.key) was the row shown for its instance and differs from \(other.key) in \($0)")
            }
        }
        if let trashedAt = loser.deletedAt {
            for row in keeperRows {
                guard let rowTrashedAt = row.deletedAt, rowTrashedAt < trashedAt else { continue }
                found.append(
                    .init(
                        .d4,
                        "\(loser.key) was the row shown for its instance, and \(row.key) of its keeper's instance, "
                            + "left after, was trashed earlier"))
            }
        }
        return found
    }

    /// What a reader may show, before and after the whole plan, in this file's own words. A reader shows, for each
    /// `instanceID`, the row `CopyOrder.pick` puts first; where rows tie, any of them ("may show"). For every
    /// `instanceID` that lost a row: if rows of it are left, each row a reader may show after must hold the user fields
    /// and tags of some row it may have shown before; if none is left, its entry is gone, and each row a reader may
    /// show after for the `instanceID` of a keeper of its rows must hold those of every row it may have shown before.
    /// Two deletes that each leave the view alone but together change it are reported here.
    private static func readerViewLoss<Key>(
        before: [DedupeSnapshot<Key>], after: [DedupeSnapshot<Key>], removed: [DedupeSnapshot<Key>],
        keepersOf: [Key: [DedupeSnapshot<Key>]]
    ) -> [DedupeInvariantViolation] {
        /// The rows of `rows` in `row`'s group and of `instance`.
        func entry(_ rows: [DedupeSnapshot<Key>], of row: DedupeSnapshot<Key>, _ instance: UUID)
            -> [DedupeSnapshot<Key>]
        {
            rows.filter { $0.id == row.id && $0.instanceID == instance }
        }
        func mayShow(_ rows: [DedupeSnapshot<Key>]) -> [DedupeSnapshot<Key>] {
            rows.filter { row in
                let listed = [row] + rows.filter { $0.key != row.key }
                let copies = listed.map {
                    CopyOrder.Copy(instanceID: $0.instanceID, modifiedAt: $0.modifiedAt, tiebreaker: $0.tiebreaker)
                }
                return CopyOrder.pick(copies) == 0
            }
        }
        var found: [DedupeInvariantViolation] = []
        var judged: [(UUID, UUID)] = []
        for row in removed where !judged.contains(where: { $0 == (row.id, row.instanceID) }) {
            judged.append((row.id, row.instanceID))
            let shownBefore = mayShow(entry(before, of: row, row.instanceID))
            let left = entry(after, of: row, row.instanceID)
            if !left.isEmpty {
                for shown in mayShow(left) where !shownBefore.contains(where: { differingFields($0, shown).isEmpty }) {
                    found.append(
                        .init(.d4, "after the plan a reader may show \(shown.key), unlike every row shown before"))
                }
                continue
            }
            let gone = entry(before, of: row, row.instanceID)
            let keeperInstances = gone.flatMap { keepersOf[$0.key] ?? [] }.map(\.instanceID)
            var compared: [UUID] = []
            for instance in keeperInstances where !compared.contains(instance) {
                compared.append(instance)
                for shown in mayShow(entry(after, of: row, instance)) {
                    for old in shownBefore {
                        found += differingFields(old, shown).map {
                            .init(
                                .d4,
                                "the entry of \(old.key) is gone, and \(shown.key), shown for its keepers' instance, "
                                    + "differs from it in \($0)")
                        }
                    }
                }
            }
        }
        return found
    }

    /// What `keeper` does not show of what a reader shows of `loser`, by name: each user field and the tags that
    /// differ; the "trash state" where one is live and the other trashed; "deletedAt" where both are trashed and
    /// `keeper`'s date is earlier (the document would leave the Trash sooner); and the "contentHash" (other bytes).
    private static func differingFields<Key>(_ loser: DedupeSnapshot<Key>, _ keeper: DedupeSnapshot<Key>) -> [String] {
        var differing: [String] = []
        switch (loser.deletedAt, keeper.deletedAt) {
        case (nil, nil): break
        case (let shownDate?, let otherDate?): if otherDate < shownDate { differing.append("deletedAt") }
        default: differing.append("trash state")
        }
        if loser.contentHash != keeper.contentHash { differing.append("contentHash") }
        func compare<Value: Equatable>(_ name: String, _ a: Value, _ b: Value) { if a != b { differing.append(name) } }
        compare("tags", loser.tags, keeper.tags)
        compare("title", loser.title, keeper.title)
        compare("documentDate", loser.documentDate, keeper.documentDate)
        compare("isInbox", loser.isInbox, keeper.isInbox)
        compare("correspondent", loser.correspondent, keeper.correspondent)
        compare("documentType", loser.documentType, keeper.documentType)
        compare("notes", loser.notes, keeper.notes)
        compare("isFavorite", loser.isFavorite, keeper.isFavorite)
        compare("deadlineDay", loser.deadlineDay, keeper.deadlineDay)
        compare("deadlineLabel", loser.deadlineLabel, keeper.deadlineLabel)
        compare("deadlineSetAt", loser.deadlineSetAt, keeper.deadlineSetAt)
        compare("deadlineDoneAt", loser.deadlineDoneAt, keeper.deadlineDoneAt)
        compare("deadlineDismissedDay", loser.deadlineDismissedDay, keeper.deadlineDismissedDay)
        compare("archiveSerialNumber", loser.archiveSerialNumber, keeper.archiveSerialNumber)
        return differing
    }

    private static func lostFields<Key>(of loser: DedupeSnapshot<Key>, against keeper: DedupeSnapshot<Key>) -> [String]
    {
        var lost: [String] = []
        func check(_ name: String, _ holds: Bool) { if !holds { lost.append("the field \(name)") } }
        check("title", loser.title == keeper.title)
        check("originalFileName", loser.originalFileName == keeper.originalFileName)
        check("sourceRaw", loser.sourceRaw == keeper.sourceRaw)
        check("documentDate", loser.documentDate == keeper.documentDate)
        check("isInbox", loser.isInbox || keeper.isInbox == loser.isInbox)
        check("correspondent", loser.correspondent == nil || keeper.correspondent == loser.correspondent)
        check("documentType", loser.documentType == nil || keeper.documentType == loser.documentType)
        check("notes", loser.notes == "" || keeper.notes == loser.notes)
        check("isFavorite", loser.isFavorite == false || keeper.isFavorite)
        check("deadlineDay", loser.deadlineDay == "" || keeper.deadlineDay == loser.deadlineDay)
        check("deadlineLabel", loser.deadlineLabel == "" || keeper.deadlineLabel == loser.deadlineLabel)
        check("deadlineSetAt", loser.deadlineSetAt == nil || keeper.deadlineSetAt == loser.deadlineSetAt)
        check("deadlineDoneAt", loser.deadlineDoneAt == nil || keeper.deadlineDoneAt == loser.deadlineDoneAt)
        check(
            "deadlineDismissedDay",
            loser.deadlineDismissedDay == "" || keeper.deadlineDismissedDay == loser.deadlineDismissedDay)
        check(
            "archiveSerialNumber",
            loser.archiveSerialNumber == 0 || keeper.archiveSerialNumber == loser.archiveSerialNumber)
        return lost
    }

    // MARK: D5

    /// A row is complete when its file is linked and holds at least one byte, and, if it names a text source, its text
    /// is linked too. (The thumbnail may be absent for good, so it is not asked for.)
    private static func isComplete<Key>(_ row: DedupeSnapshot<Key>) -> Bool {
        let hasFile = row.linkedBlobs.contains(.file) && row.fileSize >= 1
        let hasText = row.textSourceRaw.isEmpty || row.linkedBlobs.contains(.text)
        return hasFile && hasText
    }

    /// A row may be in the queue's hands unless its state is one of the four that rest: `pending`, `classify`, `done`,
    /// `failed`. So `processing` does, and so does a state this build does not know (a newer build may be working).
    private static func mayBeInFlight<Key>(_ row: DedupeSnapshot<Key>) -> Bool {
        !["pending", "classify", "done", "failed"].contains(row.processingStateRaw)
    }

    private static func deferralStates<Key>(
        of loser: DedupeSnapshot<Key>, against keeper: DedupeSnapshot<Key>, tied: Bool
    ) -> [DedupeInvariantViolation] {
        var states: [String] = []
        // The file name and the source are set once by the importer: another value is another import, not user data.
        let imported = ["the field originalFileName", "the field sourceRaw"]
        let lost = lostFields(of: loser, against: keeper)
        if loser.contentHash.isEmpty || loser.contentHash != keeper.contentHash
            || lost.contains(where: imported.contains)
        {
            states.append("inconsistent")
        }
        if !(isComplete(loser) && isComplete(keeper)) { states.append("incomplete") }
        if lost.contains(where: { !imported.contains($0) }) { states.append("conflict") }
        switch (loser.deletedAt, keeper.deletedAt) {
        case (nil, nil): break
        case (let loserDate?, let keeperDate?): if keeperDate < loserDate { states.append("trash") }
        default: states.append("trash")
        }
        if mayBeInFlight(loser) { states.append("processing") }
        if loser.hasDanglingReference { states.append("dangling reference") }
        let reason = tied ? "tied, and " : ""
        return states.map {
            .init(
                .d5, "\(loser.key) was deleted in a deferral state (\(reason)\($0)) against \(keeper.key)")
        }
    }
}
