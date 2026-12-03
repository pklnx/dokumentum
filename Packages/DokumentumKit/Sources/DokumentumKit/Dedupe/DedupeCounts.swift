/// Why a group was not reduced, as the planner and the report name it (#32, part 2). One reason per **group**: a
/// group is counted once under each reason that deferred one of its rows. A group that is reduced to one row, or
/// that has one row, is counted nowhere.
public enum DedupeDeferral: String, Hashable, Sendable, CaseIterable {
    /// The view has two minimal rows that cannot be told apart (two `nil` tokens, or equal tokens), so no run can reduce
    /// the group to one row; or the rows before a loser are tied and it does not pass against every one of them. Counted
    /// in the run that finds it, also when that run deletes another row of the group (`tiedGroups`).
    case tied
    /// The user's fields differ and the loser is not at the default, or the loser may be the copy a reader shows
    /// (`CopyOrder.pick`) and differs from the keeper in a user field or a tag, or deleting it would change what a
    /// reader may show for an `instanceID` (4c) (`deferredConflict`). Not told apart from a field conflict: all mean
    /// "deleting this row could change what a reader shows, and the planner takes no side". That is different user
    /// data, but a 4c deferral can also mean another trash state, an earlier trash date, or other bytes (a different
    /// `contentHash`) on a row a reader may show.
    case conflict
    /// One copy is in the trash and the other is not, or the keeper's `deletedAt` is earlier (`deferredTrash`).
    case trash
    /// The loser is being processed (`deferredProcessing`).
    case processing
    /// The two rows have a `contentHash` that differs or is empty, or another `originalFileName` or `sourceRaw`: copies
    /// of different imports (`inconsistentGroups`).
    case inconsistent
    /// A row is not complete, the keeper lacks a blob the loser links, or the loser's processing result is not on
    /// the keeper (`incomplete`).
    case incomplete
    /// The loser holds a tag the keeper lacks, or a reference to a tombstone or a missing target (`lossyCandidate`).
    case lossy
}

/// What a dedupe plan left alone, counted (#32, part 2). Core's pass 6 reports them in `RepairReport.dedupe` (part 3b,
/// pklnx/dokumentum-legacy#362); the Sync lab shows them from part 3c. Each counter is a number of **groups** (rows that share an `id`), see
/// `DedupeDeferral`.
public struct DedupeCounts: Hashable, Sendable {
    public var tiedGroups: Int
    public var deferredConflict: Int
    public var deferredTrash: Int
    public var deferredProcessing: Int
    public var inconsistentGroups: Int
    public var incomplete: Int
    public var lossyCandidate: Int
    /// **Groups** (as every counter here) that have deletes planned but wait for the settle length (G-settle), or for
    /// a mode that deletes (`DedupeSettlePlan.settling`). Not rows: a group's deletes go together or not at all. The
    /// planner never sets it: Core's gate does (part 3).
    public var settling: Int

    public init(
        tiedGroups: Int = 0, deferredConflict: Int = 0, deferredTrash: Int = 0, deferredProcessing: Int = 0,
        inconsistentGroups: Int = 0, incomplete: Int = 0, lossyCandidate: Int = 0, settling: Int = 0
    ) {
        self.tiedGroups = tiedGroups
        self.deferredConflict = deferredConflict
        self.deferredTrash = deferredTrash
        self.deferredProcessing = deferredProcessing
        self.inconsistentGroups = inconsistentGroups
        self.incomplete = incomplete
        self.lossyCandidate = lossyCandidate
        self.settling = settling
    }

    /// The counts of `deferrals`: one per group under each reason.
    public init<Group: Hashable>(_ deferrals: [DedupeDeferral: Set<Group>]) {
        func count(_ reason: DedupeDeferral) -> Int { deferrals[reason]?.count ?? 0 }
        self.init(
            tiedGroups: count(.tied), deferredConflict: count(.conflict), deferredTrash: count(.trash),
            deferredProcessing: count(.processing), inconsistentGroups: count(.inconsistent),
            incomplete: count(.incomplete), lossyCandidate: count(.lossy))
    }

    /// Whether nothing was deferred.
    public var isZero: Bool { self == DedupeCounts() }
}
