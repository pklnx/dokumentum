import DokumentumKit
import Foundation

/// **The one pick for tags, correspondents and document types sharing an `instanceID`** (pklnx/dokumentum-legacy#331), the counterpart of
/// `DocumentCopies`. Two devices that import one folder before they sync make two rows with the same `id`,
/// `instanceID`, name and `createdAt` (`ArchiveImporter` inserts by `instanceID`); the token `tiebreaker` (V5) tells
/// them apart. **The copies are kept** (the maintainer's decision on pklnx/dokumentum-legacy#331): no code path deletes one. Every reader and
/// every writer meets one of them, the pick, and the other copies stay hidden rows.
///
/// **The pick** is `CopyOrder.pick` with one constant date for every copy (`date`), as `CopyOrder.pick` prescribes for
/// metadata: the smallest token decides, and a row with a token comes before one without. **Pick, then filter:** the
/// pick is taken among **all** rows of an `instanceID`, tombstones included, and only then is its liveness, rule or name
/// read. A tombstone pick next to a live hidden copy is a tombstone everywhere.
///
/// **Tied groups** (`uniquePick` is `nil`: no token on two rows, or equal tokens; CloudKit Development data only) have
/// no pick that is the same in every context. Matching, the checks and the classification write leave them out
/// (`MatchingStore.picks`), as pklnx/dokumentum-legacy#205 and pklnx/dokumentum-legacy#207 left out every copy; the readers show the first of them in fetch order.
///
/// It is the helper for what a caller fetched: the SQL of a fetch is never changed, the order is applied in memory.
public enum MetadataCopies {
    /// The one date every metadata copy is given for `CopyOrder.pick`: never `createdAt` (`CopyOrder.pick`, step 1).
    static let date = Date(timeIntervalSinceReferenceDate: 0)

    /// What `CopyOrder` reads of a row.
    static func copy(_ record: any MetadataCopy) -> CopyOrder.Copy {
        CopyOrder.Copy(instanceID: record.instanceID, modifiedAt: date, tiebreaker: record.tiebreaker)
    }

    /// The pick among `rows`, the rows of one `instanceID` in fetch order; the earlier place decides a tie. `nil` for
    /// no rows.
    static func pick<T: MetadataCopy>(_ rows: [T]) -> T? {
        CopyOrder.pick(rows.map { copy($0) }).map { rows[$0] }
    }

    /// The pick among `tags`, the rows of one `instanceID` in fetch order (`pick(_:)`), for the app's Debug-only Sync lab,
    /// which writes the tag the library shows.
    public static func pick(tags: [Tag]) -> Tag? { pick(tags) }

    /// The pick among `rows` (one `instanceID`) when it is unique (`CopyOrder.uniquePick`); `nil` for a tied group.
    static func uniquePick<T: MetadataCopy>(_ rows: [T]) -> T? {
        CopyOrder.uniquePick(rows.map { copy($0) }).map { rows[$0] }
    }

    /// `rows` grouped by `instanceID`, the groups in the order of their first row, each group in fetch order.
    static func groups<T: MetadataCopy>(_ rows: [T]) -> [[T]] {
        var index: [UUID: Int] = [:]
        var groups: [[T]] = []
        for row in rows {
            if let at = index[row.instanceID] {
                groups[at].append(row)
            } else {
                index[row.instanceID] = groups.count
                groups.append([row])
            }
        }
        return groups
    }

    /// All rows, in fetch order except that each `instanceID`'s rows are together, its pick first and then the other
    /// copies in pick order. `RowRecords.add`, which keeps the first record of an `instanceID`, then keeps the pick.
    static func ordered<T: MetadataCopy>(_ rows: [T]) -> [T] {
        groups(rows).flatMap { group -> [T] in
            guard group.count > 1 else { return group }
            var rest = group
            var sorted: [T] = []
            while let index = CopyOrder.pick(rest.map { copy($0) }) { sorted.append(rest.remove(at: index)) }
            return sorted
        }
    }

    /// The pick of each `instanceID`, tombstones included, tied groups too (their first row in fetch order): what the
    /// readers show. In the order of `ordered(_:)`.
    static func picks<T: MetadataCopy>(_ rows: [T]) -> [T] {
        groups(rows).compactMap { pick($0) }
    }

    /// The pick of each `instanceID`, tombstones included, **without tied groups**: what matching, the checks and the
    /// classification write meet. In the order of `ordered(_:)`.
    static func uniquePicks<T: MetadataCopy>(_ rows: [T]) -> [T] {
        groups(rows).compactMap { uniquePick($0) }
    }

    /// The `instanceID`s whose rows have no unique pick (`uniquePick` is `nil`).
    static func tied<T: MetadataCopy>(_ rows: [T]) -> Set<UUID> {
        Set(groups(rows).filter { $0.count > 1 && uniquePick($0) == nil }.compactMap(\.first?.instanceID))
    }

    // MARK: Conflicts and counts

    /// How copies relate to each other, per run of the repair (`RepairReport.metadataCopies`): never resolved, only
    /// counted. A **conflict** is a group whose rows differ in a compared field (`fieldRules`); the pick is shown and
    /// applied until the record is saved again (the maintainer's option (a) on pklnx/dokumentum-legacy#331).
    public struct Counts: Sendable, Equatable {
        /// `instanceID`s with more than one row.
        public var groups = 0
        /// Of those, the groups without a unique pick.
        public var tied = 0
        /// Of those, the groups whose rows differ in a compared field.
        public var differing = 0

        public init(groups: Int = 0, tied: Int = 0, differing: Int = 0) {
            (self.groups, self.tied, self.differing) = (groups, tied, differing)
        }

        static func + (lhs: Counts, rhs: Counts) -> Counts {
            Counts(
                groups: lhs.groups + rhs.groups, tied: lhs.tied + rhs.tied, differing: lhs.differing + rhs.differing)
        }
    }

    /// What one field of a copy is to the comparison of copies (`differing`), for every attribute and relationship of
    /// `Tag`, `Correspondent` and `DocumentType` (`MetadataCopiesTests` checks the table against the schema).
    enum FieldRule: Equatable {
        /// Compared as stored.
        case compared
        /// Compared after resolving it through the merge chains, as the readers resolve it.
        case comparedResolved
        /// Not compared, for the stated reason.
        case ignored(String)
    }

    /// The rule for every field, by entity and field name.
    static let fieldRules: [String: [String: FieldRule]] = {
        let shared: [String: FieldRule] = [
            "id": .compared,
            "name": .compared,
            "matchModeRaw": .compared,
            "matchPattern": .compared,
            "instanceID": .ignored("the group's key: equal by definition"),
            "createdAt": .ignored("equal on importer copies, and no pick reads it"),
            "mergedAt": .ignored("differs whenever two devices merge one record, and no reader shows it"),
            "mergedIntoID": .ignored(
                "the repair merges only the pick, the same on every device, so a merged pick next to a live hidden copy "
                    + "differs for good; no reader reads the hidden copy's liveness (pick, then filter)"),
            "tiebreaker": .ignored("the order key"),
            "documents": .ignored("an inverse: a document links one copy and reads it by `instanceID`"),
        ]
        return [
            "Tag": shared.merging([
                "colorHex": .compared,
                "parent": .comparedResolved,
                "children": .ignored("an inverse of `parent`, which is compared"),
            ]) { $1 },
            "Correspondent": shared,
            "DocumentType": shared,
        ]
    }()

    /// The compared fields of one row (`fieldRules`), `parent` resolved by `resolve`.
    private struct Compared: Equatable {
        var id: UUID
        var name: String
        var matchModeRaw: String
        var matchPattern: String
        var colorHex: String?
        var parent: UUID?
    }

    private static func compared(_ tag: Tag, resolve: (UUID) -> UUID) -> Compared {
        Compared(
            id: tag.id, name: tag.name, matchModeRaw: tag.matchModeRaw, matchPattern: tag.matchPattern,
            colorHex: tag.colorHex, parent: tag.parent.map { resolve($0.instanceID) })
    }

    private static func compared(_ record: Correspondent) -> Compared {
        Compared(
            id: record.id, name: record.name, matchModeRaw: record.matchModeRaw, matchPattern: record.matchPattern)
    }

    private static func compared(_ record: DocumentType) -> Compared {
        Compared(
            id: record.id, name: record.name, matchModeRaw: record.matchModeRaw, matchPattern: record.matchPattern)
    }

    /// The `instanceID`s whose rows differ in a compared field. A tag's parent is compared after `resolve` (an
    /// `instanceID` to the live end of its merge chain, or itself), so a merge that re-pointed the pick's parent while
    /// the hidden copy keeps the loser as its parent is no difference.
    static func differing(tags: [Tag], resolve: (UUID) -> UUID) -> Set<UUID> {
        differing(tags) { compared($0, resolve: resolve) }
    }

    static func differing(correspondents: [Correspondent]) -> Set<UUID> { differing(correspondents, compared) }

    static func differing(documentTypes: [DocumentType]) -> Set<UUID> { differing(documentTypes, compared) }

    private static func differing<T: MetadataCopy>(_ rows: [T], _ fields: (T) -> Compared) -> Set<UUID> {
        Set(
            groups(rows).filter { group in
                guard group.count > 1, let first = group.first.map(fields) else { return false }
                return group.dropFirst().contains { fields($0) != first }
            }.compactMap(\.first?.instanceID))
    }

    /// The counts of one kind's rows, given the `instanceID`s that differ.
    private static func counts<T: MetadataCopy>(_ rows: [T], differing: Set<UUID>) -> Counts {
        let groups = groups(rows).filter { $0.count > 1 }
        return Counts(
            groups: groups.count, tied: groups.filter { uniquePick($0) == nil }.count,
            differing: groups.filter { $0.first.map { differing.contains($0.instanceID) } ?? false }.count)
    }

    /// The counts over every tag, correspondent and document type row, as one fetch read them. `chains` follows a
    /// tag parent to the live end of its merge chain (the repair's planning read).
    static func counts(
        tags: [Tag], correspondents: [Correspondent], documentTypes: [DocumentType], chains: MetadataChains
    ) -> Counts {
        let resolve = { (instanceID: UUID) -> UUID in
            if case .live(let end)? = chains.end(of: instanceID) { return end }
            return instanceID
        }
        return counts(tags, differing: differing(tags: tags, resolve: resolve))
            + counts(correspondents, differing: differing(correspondents: correspondents))
            + counts(documentTypes, differing: differing(documentTypes: documentTypes))
    }
}

/// A row `MetadataCopies` picks: a tag, correspondent or document type.
protocol MetadataCopy: AnyObject {
    var instanceID: UUID { get }
    var tiebreaker: UUID? { get }
    var isLive: Bool { get }
}

extension Tag: MetadataCopy {}
extension Correspondent: MetadataCopy {}
extension DocumentType: MetadataCopy {}
