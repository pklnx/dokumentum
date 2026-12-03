import Foundation

/// The order of the saved views in the sidebar (pklnx/dokumentum-legacy#15), the same on every device. `SavedView.sortOrder` is an `Int`
/// with gaps, so a move writes only the moved view's number and moves on two devices merge per record.
/// - **Sort:** by `sortOrder`, then `createdAt` at millisecond precision, then `instanceID` (its `uuidString`), so two
///   views with equal numbers (created on two devices at the same time) are ordered the same everywhere. Milliseconds,
///   because a date the CloudKit mirroring brings back is cut to them, while the creating device keeps the full value
///   (review B2 of pklnx/dokumentum-legacy#249): at full precision, two views created within one millisecond would sort by `createdAt` on one
///   device and by `instanceID` on the other.
/// - **Append:** a new view gets the highest `sortOrder` plus `gap`.
/// - **Move:** the moved view gets the midpoint between its new neighbours, one record written. At the start or the
///   end it gets the neighbour's number minus or plus `gap`.
/// - **Renumber:** when no integer is left between the neighbours, every view gets a fresh number in steps of `gap`,
///   in the new order, in one save. With a gap of 1,024 that happens after about ten moves into the same gap.
/// - **Extreme numbers** (a synced value near `Int.max` or `Int.min`, from another build or a damaged record) never
///   trap: every step is computed without overflow. An append past `Int.max` takes the highest number itself, so the
///   new view sorts after the others by its later `createdAt`; a move past either end renumbers instead.
public enum SavedViewOrder {
    /// The step between two views' numbers.
    public static let gap = 1_024

    /// What the order reads of one view.
    public struct Entry: Hashable, Sendable {
        public var instanceID: UUID
        public var sortOrder: Int
        public var createdAt: Date

        public init(instanceID: UUID, sortOrder: Int, createdAt: Date) {
            self.instanceID = instanceID
            self.sortOrder = sortOrder
            self.createdAt = createdAt
        }
    }

    /// `entries` in sidebar order.
    public static func sorted(_ entries: [Entry]) -> [Entry] {
        entries.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            let (left, right) = (milliseconds(lhs.createdAt), milliseconds(rhs.createdAt))
            if left != right { return left < right }
            return lhs.instanceID.uuidString < rhs.instanceID.uuidString
        }
    }

    /// `date` in whole milliseconds since 1970, rounded down, as the order compares it. A value one microsecond or less
    /// below a whole millisecond counts as that millisecond: a date the other device read back as exactly `n` ms can
    /// arrive a rounding error below it after its conversions (`Double` holds about a quarter of a microsecond at
    /// today's dates), and it must not fall into `n - 1`.
    public static func milliseconds(_ date: Date) -> Int64 {
        let value = (date.timeIntervalSince1970 * 1_000 + 0.001).rounded(.down)
        // Dates far outside any device's clock (a damaged record) clamp instead of trapping.
        return Int64(exactly: value) ?? (value < 0 ? Int64.min : Int64.max)
    }

    /// The number of a view appended after `entries`: the highest number plus `gap`, or `gap` for the first view.
    public static func appended(after entries: [Entry]) -> Int {
        let highest = entries.map(\.sortOrder).max() ?? 0
        let (next, overflow) = highest.addingReportingOverflow(gap)
        return overflow ? highest : next
    }

    /// The numbers to write so that the view `instanceID` stands at `index` of the sidebar order (an index into the
    /// order without the moved view, clamped to it): one entry for a move into a gap, every changed view for a
    /// renumbering, none when the view already stands there or is not in `entries`.
    public static func move(_ instanceID: UUID, to index: Int, in entries: [Entry]) -> [UUID: Int] {
        let order = sorted(entries)
        guard let current = order.firstIndex(where: { $0.instanceID == instanceID }) else { return [:] }
        var others = order
        let moved = others.remove(at: current)
        let target = min(max(index, 0), others.count)
        guard target != current else { return [:] }
        let before = target > 0 ? others[target - 1].sortOrder : nil
        let after = target < others.count ? others[target].sortOrder : nil
        switch (before, after) {
        case (let before?, let after?) where midpoint(before, after).map { $0 > before && $0 < after } == true:
            return [instanceID: midpoint(before, after) ?? before]
        case (let before?, nil) where !before.addingReportingOverflow(gap).overflow:
            return [instanceID: before + gap]
        case (nil, let after?) where !after.subtractingReportingOverflow(gap).overflow:
            return [instanceID: after - gap]
        default:
            others.insert(moved, at: target)
            var numbers: [UUID: Int] = [:]
            for (position, entry) in others.enumerated() where entry.sortOrder != (position + 1) * gap {
                numbers[entry.instanceID] = (position + 1) * gap
            }
            return numbers
        }
    }

    /// The integer midpoint of `low` and `high`, rounded towards `low`, without overflow; `nil` unless `low < high`.
    static func midpoint(_ low: Int, _ high: Int) -> Int? {
        guard low < high else { return nil }
        // `high - low` may not fit an `Int` (from near `Int.min` to near `Int.max`), but it fits a `UInt`.
        let distance = UInt(bitPattern: high &- low)
        return low &+ Int(bitPattern: distance / 2)
    }
}
