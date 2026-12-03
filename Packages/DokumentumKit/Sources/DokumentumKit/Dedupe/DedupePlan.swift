/// One change the dedupe makes (#281, part 2). Rows are named by `Key`, never by `instanceID`: copies share one.
public enum DedupeOperation<Key: Hashable & Comparable & Sendable>: Hashable, Sendable {
    /// Deletes `loser`. `keeper` is a minimal row of the group that precedes it and holds everything `loser` holds;
    /// it is **not** written to: no `modifiedAt`, no tag, no blob link. The loser's own blobs go with it by cascade.
    /// The keeper is not optional: a delete without one cannot be expressed.
    case delete(loser: Key, keeper: Key)

    public var loser: Key {
        switch self {
        case .delete(let loser, _): loser
        }
    }

    public var keeper: Key {
        switch self {
        case .delete(_, let keeper): keeper
        }
    }
}

/// An ordered list of dedupe operations. `RepairPlan` and `RepairOperation` stay delete-free (I1); the one place that
/// plans a delete is here, and `DedupeInvariants` checks it.
public struct DedupePlan<Key: Hashable & Comparable & Sendable>: Hashable, Sendable {
    public var operations: [DedupeOperation<Key>]

    public init(_ operations: [DedupeOperation<Key>] = []) {
        self.operations = operations
    }

    public var isEmpty: Bool { operations.isEmpty }
}

/// What applying a plan to a list of rows did.
public struct DedupeApplication<Key: Hashable & Comparable & Sendable>: Hashable, Sendable {
    public var rows: [DedupeSnapshot<Key>]
    public var applied: [DedupeOperation<Key>]
    /// Operations whose loser or keeper was not there (any more) or not of one group; the next run plans again.
    public var skipped: [DedupeOperation<Key>]
}

extension DedupePlan {
    /// The plan's operations in order on a copy of `rows`: used to simulate the store in tests and the property
    /// test. An operation applies only if its loser and its keeper are present, are different rows and share an `id`
    /// (a delete of a row that is already gone is a no-op, as in the store).
    public func apply(to rows: [DedupeSnapshot<Key>]) -> DedupeApplication<Key> {
        var rows = rows
        var applied: [DedupeOperation<Key>] = []
        var skipped: [DedupeOperation<Key>] = []
        for operation in operations {
            guard operation.loser != operation.keeper,
                let loser = rows.first(where: { $0.key == operation.loser }),
                let keeper = rows.first(where: { $0.key == operation.keeper }), loser.id == keeper.id
            else {
                skipped.append(operation)
                continue
            }
            rows.removeAll { $0.key == operation.loser }
            applied.append(operation)
        }
        return DedupeApplication(rows: rows, applied: applied, skipped: skipped)
    }
}
