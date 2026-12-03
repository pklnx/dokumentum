import Foundation

/// The order of the copies of one record (#32, part 1a, pklnx/dokumentum-legacy#335). Two rows can be equal in `id`, `instanceID` and
/// `createdAt`: the importer makes them when two devices import one folder. Nothing but the token `tiebreaker`
/// (schema V5) tells them apart, and every device must come to the same answer. The functions work on a small value
/// the caller fills from its row, so Kit knows no model. **`pick` is called** through `DocumentCopies` (Core, part
/// 1b-W, pklnx/dokumentum-legacy#339) by every writer and every check before a save, and by every reader and the list (part 1b-R, pklnx/dokumentum-legacy#344);
/// for tags, correspondents and document types, `pick` and `uniquePick` are called through `MetadataCopies` (pklnx/dokumentum-legacy#331).
/// **`precedes` is called by `DedupePlanner` and `DedupeInvariants`** (part 2, pklnx/dokumentum-legacy#336), which only plan: nothing in Core
/// reads them yet (part 3, #38), so nothing is deleted.
///
/// Two functions, not one order, and neither is passed to the other's callers:
/// - `precedes(_:_:)` is for **deletes**. It reads no date.
/// - `pick(_:)` is for **readers**: which copy a list, a loader or a write uses. It reads `modifiedAt` first.
///
/// Tokens compare by `uuidString`, as `instanceID` does: a `UUID` has no order of its own, and a string order is the
/// same on every device.
public enum CopyOrder {
    /// What the order reads of one row. `createdAt` is not here: neither function reads it.
    public struct Copy: Hashable, Sendable {
        public var instanceID: UUID
        public var modifiedAt: Date
        /// `nil` for a row a V4 build wrote, or that migrated from V4.
        public var tiebreaker: UUID?

        public init(instanceID: UUID, modifiedAt: Date, tiebreaker: UUID?) {
            self.instanceID = instanceID
            self.modifiedAt = modifiedAt
            self.tiebreaker = tiebreaker
        }
    }

    /// Whether `a` is ordered before `b`: the **delete side**, where a copy may go only if another copy is known to
    /// come before it. **No date is read**, so a date that the other device reads back with another
    /// sub-millisecond part cannot change the answer.
    /// - Different `instanceID`: by `instanceID.uuidString`.
    /// - The same `instanceID`: only if both tokens are non-nil and `a`'s is smaller.
    /// - The same `instanceID` with a `nil` token on either side, or equal tokens: unordered (`false` both ways).
    ///
    /// **A strict partial order, not a strict weak ordering.** A row `x` with a `nil` token is unordered with `y` and
    /// `z` (same `instanceID`), while `z` can precede `y`; unordered is not transitive. So **never pass it to `sort`,
    /// `sorted`, `min` or `max`**: their result would depend on the input order and differ between devices. Use `pick`
    /// where one row must be chosen.
    public static func precedes(_ a: Copy, _ b: Copy) -> Bool {
        guard a.instanceID == b.instanceID else { return a.instanceID.uuidString < b.instanceID.uuidString }
        guard let left = a.tiebreaker, let right = b.tiebreaker else { return false }
        return left.uuidString < right.uuidString
    }

    /// The index in `copies` of the one a reader uses, or `nil` if there is none: the **reader side**. `copies` are
    /// the rows of one `instanceID`, in the order the fetch returned them. A total order, so it is safe to sort by:
    /// 1. The later `modifiedAt` comes first, in whole milliseconds (`SavedViewOrder.milliseconds`: rounded down,
    ///    a value one microsecond or less below a millisecond counts as it). The maintainer's decision: when copies
    ///    differ, the last modified copy is shown. Milliseconds, because a date the CloudKit mirroring brings back
    ///    may differ from the editing device's full value in its sub-millisecond part; how CloudKit rounds it is not
    ///    known (the one-microsecond rule absorbs a rounding of up to that size).
    ///    Only `Document` has a `modifiedAt`. For `Tag`, `Correspondent` and `DocumentType` (picked since pklnx/dokumentum-legacy#331, through
    ///    `MetadataCopies` in Core) and `SavedView` (not picked yet), the caller passes **one constant date for all
    ///    copies, never `createdAt`**: the copies tie on the date and the token alone decides, so the pick is always a
    ///    minimal row of `precedes`. `createdAt` would turn the order round (the **later** copy would win, where today's
    ///    rule keeps the oldest), and it differs between devices below a millisecond and never changes, so a different
    ///    pick would never heal.
    ///    **A date read back may be one whole millisecond later** if CloudKit rounds to nearest: two copies within one
    ///    millisecond can then be picked differently on two devices, until the next edit. Since pklnx/dokumentum-legacy#339 a write stores whole
    ///    milliseconds (`CopyDates`), so rows written by that build do not have this residual; rows written before it do.
    /// 2. A row with a token comes before a row without one.
    /// 3. The smaller token (`uuidString`) comes first. Equal tokens are a tie.
    /// 4. The earlier place in `copies`: the last resort, for ties between rows without tokens and for equal tokens.
    ///
    /// Among copies equal in `modifiedAt`, the pick is a minimal row of `precedes`: the smallest token, or a row
    /// without a token only if none has one. So where a delete is possible, the copy that is shown is the one that
    /// stays. `createdAt` is not read.
    public static func pick(_ copies: [Copy]) -> Int? {
        guard var best = copies.indices.first else { return nil }
        for index in copies.indices.dropFirst() where readsBefore(copies[index], copies[best]) { best = index }
        return best
    }

    /// `pick(copies)` when no other copy ties with it on steps 1 to 3 of `pick`, and `nil` when the top is tied (two
    /// rows without a token, or equal tokens, at the same date) or `copies` is empty: the **unique pick**, whose answer
    /// does not depend on the order of `copies` (pklnx/dokumentum-legacy#331). Tags, correspondents and document types are picked by it with
    /// one constant date for every copy (`pick`, step 1), so the token alone decides; a group without a unique pick
    /// (a **tied** group) is left out wherever a pick that differs between contexts would make a write back off.
    public static func uniquePick(_ copies: [Copy]) -> Int? {
        guard let best = pick(copies) else { return nil }
        let tied = copies.indices.contains { index in
            index != best && !readsBefore(copies[best], copies[index])
        }
        return tied ? nil : best
    }

    /// Whether `a` comes strictly before `b` by steps 1 to 3 of `pick`; the place in the list (step 4) is the caller's,
    /// because it keeps the first of equals.
    private static func readsBefore(_ a: Copy, _ b: Copy) -> Bool {
        let (left, right) = (SavedViewOrder.milliseconds(a.modifiedAt), SavedViewOrder.milliseconds(b.modifiedAt))
        if left != right { return left > right }
        switch (a.tiebreaker, b.tiebreaker) {
        case (nil, nil): return false
        case (_?, nil): return true
        case (nil, _?): return false
        case (let x?, let y?): return x.uuidString < y.uuidString
        }
    }
}
