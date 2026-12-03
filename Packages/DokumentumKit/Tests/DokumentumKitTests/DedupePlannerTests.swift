import DokumentumKit
import Foundation
import Testing

/// `DedupePlanner` (#32, part 2, pklnx/dokumentum-legacy#336): which copy of a document may be deleted, and the keeper rule (B9). The
/// conditions of the table are in `DedupeConditionTests`, the invariants in `DedupeInvariantsTests`, the property test
/// in `DedupePropertyTests`.
struct DedupePlannerTests {
    typealias Row = DedupeRow
    static func row(
        _ key: Int, instance: Int = 1, token: Int?, _ edit: (inout Row) -> Void = { _ in }
    ) -> Row {
        DedupeFixture.row(key, instance: instance, token: token, edit)
    }

    /// The places a row can have in the lemma's groups: instance 1 or 2, the token `nil` or one of two.
    static let places: [(instance: Int, token: Int?)] = [(1, nil), (1, 1), (1, 2), (2, nil), (2, 1)]

    /// Whether `row` has a row before it in `rows`.
    static func hasPredecessor(_ row: Row, in rows: [Row]) -> Bool {
        rows.contains { CopyOrder.precedes($0.orderCopy, row.orderCopy) }
    }

    // MARK: 1. The lemma

    /// Test 1. For every non-empty view of every group of up to 5 rows (tokens distinct, equal or `nil`; every other
    /// condition met, so the plan deletes whenever it may), the plan deletes only rows that have a preceding row in
    /// the view and never a minimal row of the whole group, and its keeper is a minimal row of the view.
    @Test func thePlanNeverDeletesAMinimalRowOfTheWholeGroup() {
        var deletions = 0
        var plans = 0
        var failed = false
        for size in 1...5 where !failed {
            var choices = [[Int]](repeating: [], count: 1)
            for _ in 0..<size { choices = choices.flatMap { prefix in Self.places.indices.map { prefix + [$0] } } }
            for choice in choices where !failed {
                let group = choice.enumerated().map { key, place in
                    Self.row(key, instance: Self.places[place].instance, token: Self.places[place].token)
                }
                for mask in 1..<(1 << size) where !failed {
                    let view = group.indices.filter { mask & (1 << $0) != 0 }.map { group[$0] }
                    let plan = DedupePlanner.plan(view).plan
                    plans += 1
                    for operation in plan.operations {
                        deletions += 1
                        let loser = group[operation.loser]
                        let keeper = group[operation.keeper]
                        let at = "places \(choice), view \(mask)"
                        expectOnce(
                            Self.hasPredecessor(loser, in: view), "\(at): no row of the view precedes the loser",
                            failed: &failed)
                        expectOnce(Self.hasPredecessor(loser, in: group), "\(at): a minimal row goes", failed: &failed)
                        expectOnce(
                            CopyOrder.precedes(keeper.orderCopy, loser.orderCopy), "\(at): the keeper does not precede",
                            failed: &failed)
                        expectOnce(
                            !Self.hasPredecessor(keeper, in: view), "\(at): the keeper is not minimal", failed: &failed)
                        expectOnce(
                            !plan.operations.map(\.loser).contains(keeper.key), "\(at): the keeper goes too",
                            failed: &failed)
                    }
                }
            }
        }
        // Not vacuous: the enumeration has groups that are reduced.
        #expect(plans > 100_000 || failed)
        #expect(deletions > 10_000 || failed)
    }

    // MARK: 2. B2

    /// A record of the union: its place by the token it really has.
    struct Record {
        var instance: Int
        var token: Int
    }

    /// Test 2 (B2). A group seen by two devices, one holding `nil` where the other holds a token (a device that
    /// received the row on V4). Both plans applied to the union with delete-wins leave at least one row, and every
    /// row that is minimal by the real tokens survives, so the same row when it is unique.
    @Test func twoDevicesWithAStaleNilNeverDeleteEveryCopy() {
        let kinds: [Record] = [
            Record(instance: 1, token: 1), Record(instance: 1, token: 2), Record(instance: 2, token: 1),
        ]
        var checked = 0
        var failed = false
        for first in kinds.indices where !failed {
            for second in kinds.indices where !failed {
                for third in kinds.indices where !failed {
                    let records = [kinds[first], kinds[second], kinds[third]]
                    let truth = records.enumerated().map { Self.row($0, instance: $1.instance, token: $1.token) }
                    for viewA in 1..<8 {
                        for viewB in 1..<8 {
                            for staleA in 0..<8 {
                                for staleB in 0..<8 {
                                    func seen(_ view: Int, _ stale: Int) -> [Row] {
                                        truth.indices.filter { view & (1 << $0) != 0 }.map { index in
                                            stale & (1 << index) != 0
                                                ? Self.row(index, instance: records[index].instance, token: nil)
                                                : truth[index]
                                        }
                                    }
                                    let doomed =
                                        Set(DedupePlanner.plan(seen(viewA, staleA)).plan.operations.map(\.loser))
                                        .union(DedupePlanner.plan(seen(viewB, staleB)).plan.operations.map(\.loser))
                                    let union = Set(truth.indices).subtracting(viewMissing(viewA | viewB))
                                    let survivors = union.subtracting(doomed)
                                    let at = "records \(records), views \(viewA) \(viewB), stale \(staleA) \(staleB)"
                                    expectOnce(!survivors.isEmpty, "\(at): every copy was deleted", failed: &failed)
                                    for index in union
                                    where !Self.hasPredecessor(truth[index], in: union.map { truth[$0] }) {
                                        expectOnce(
                                            survivors.contains(index), "\(at): the minimal row \(index) was deleted",
                                            failed: &failed)
                                    }
                                    checked += 1
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(checked > 50_000 || failed)
    }

    /// The rows (of three) that neither device saw, by index.
    private func viewMissing(_ seen: Int) -> Set<Int> {
        Set((0..<3).filter { seen & (1 << $0) == 0 })
    }

    // MARK: 3. B1, pure

    /// A group with two tied minimal rows (so the keeper's name is a choice), a chain and a loser that fails.
    static var richGroup: [Row] {
        [
            row(1, instance: 1, token: nil), row(2, instance: 1, token: nil), row(3, instance: 2, token: 4),
            row(4, instance: 2, token: 7), row(5, instance: 3, token: nil) { $0.title = "other" },
        ]
    }

    /// Test 3 (B1), part one: **no date decides which row survives.** Where no pair differs in user data, so nothing
    /// can be deferred for the shown copy, the plan is identical for every assignment of `createdAt` and `modifiedAt`
    /// values (fractions .2, .7, and 1 µs below a boundary, and a minute either way).
    @Test func thePlanDoesNotDependOnAnyDateWhereTheRowsAgree() {
        let dates = DedupeFixture.awkwardDates + [DedupeFixture.epoch.addingTimeInterval(-60), Self.later]
        let reference = DedupePlanner.plan(Self.richGroup)
        #expect(!reference.plan.isEmpty)
        var checked = 0
        var failed = false
        for assignment in 0..<(dates.count * dates.count * dates.count * dates.count * dates.count) {
            var rest = assignment
            var group = Self.richGroup
            for index in group.indices {
                group[index].createdAt = dates[rest % dates.count]
                group[index].modifiedAt = dates[(rest / dates.count + index) % dates.count]
                rest /= dates.count
            }
            if expectOnce(
                DedupePlanner.plan(group) == reference, "assignment \(assignment): the plan differs", failed: &failed)
            {
                checked += 1
            }
        }
        #expect(checked == 16_807 || failed)
    }

    static let later = DedupeFixture.epoch.addingTimeInterval(60)

    /// A group in which a date can matter: two tied minimal rows (instance 1) that hold a tag and the favorite, then
    /// three rows of larger instances, two at the defaults (they differ from the minimal rows) and one that holds the
    /// same data.
    static var shownGroup: [Row] {
        let held: (inout Row) -> Void = {
            $0.tags = [uuid(31)]
            $0.isFavorite = true
        }
        return [
            row(1, instance: 1, token: nil, held), row(2, instance: 1, token: nil, held),
            row(3, instance: 2, token: 4), row(4, instance: 2, token: 7, held), row(5, instance: 3, token: nil),
        ]
    }

    /// Test 3 (B1), part two: **a date decides only whether a pair is deferred, never which row is the keeper.** For every
    /// assignment of `modifiedAt` (7 values) and of `createdAt`: each operation names the keeper that the date-free
    /// order names; the minimal rows always stay; row 5, the only row of its `instanceID` and unlike its keepers, never
    /// goes; row 3 (unlike the keepers, with a sibling) goes only where row 4 and both keepers read before it; row 4
    /// (equal to the keepers, with a sibling that differs) goes where a reader does not show it over row 3, and where
    /// row 3 goes in the same plan (then no sibling that differs stays); and
    /// in a second group (a pair, one minimal row) the loser is not deleted exactly when the group is counted as a
    /// conflict.
    @Test func aDateOnlyTurnsADeleteIntoADeferral() {
        let dates = DedupeFixture.awkwardDates + [DedupeFixture.epoch.addingTimeInterval(-60), Self.later]
        let other = uuid(501)
        let pair = [
            DedupeFixture.row(6, instance: 1, token: 1, group: other) { $0.isFavorite = true },
            DedupeFixture.row(7, instance: 1, token: 2, group: other),
        ]
        let free = DedupePlanner.plan(DedupeFixture.keeperFirstDates(Self.shownGroup + pair))
        #expect(
            free.plan.operations.map(\.loser) == [4, 7],
            "keepers shown: row 4 goes (row 3 is shown over it), row 3 is held by its sibling")
        var goes3 = 0
        var goes4 = 0
        var defers4 = 0
        var failed = false
        for assignment in 0..<(dates.count * dates.count * dates.count * dates.count * dates.count) {
            var group = Self.shownGroup + pair
            // The five digits of the assignment for the rows of the first group; the pair reads two others.
            let weights = [1, 7, 49, 343, 2_401, 3, 11]
            for index in group.indices {
                group[index].modifiedAt = dates[(assignment / weights[index]) % dates.count]
                group[index].createdAt = dates[(assignment / weights[index] + index) % dates.count]
            }
            let outcome = DedupePlanner.plan(group)
            let at = "assignment \(assignment)"
            let losers = outcome.plan.operations.map(\.loser)
            expectOnce(
                outcome.plan.operations.allSatisfy { DedupeFixture.namedKeeper(of: $0.loser, in: group) == $0.keeper },
                "\(at): a date picked another keeper", failed: &failed)
            expectOnce(
                losers.allSatisfy { ![1, 2, 5].contains($0) }, "\(at): a row that must stay goes", failed: &failed)
            func shown(_ a: Int, over b: Int) -> Bool {
                let copies = [group[a - 1], group[b - 1]].map { row in
                    CopyOrder.Copy(instanceID: row.instanceID, modifiedAt: row.modifiedAt, tiebreaker: row.tiebreaker)
                }
                return CopyOrder.pick(copies) == 0
            }
            let fourShown = shown(4, over: 3)
            let threeMayGo = !shown(3, over: 4) && !shown(3, over: 1) && !shown(3, over: 2)
            expectOnce(
                losers.contains(4) == (!fourShown || threeMayGo), "\(at): row 4 and the reader disagree",
                failed: &failed)
            expectOnce(losers.contains(3) == threeMayGo, "\(at): row 3 and the reader disagree", failed: &failed)
            let pairGoes = outcome.plan.operations.contains(.delete(loser: 7, keeper: 6))
            let pairCounted = outcome.deferrals[.conflict]?.contains(other) ?? false
            expectOnce(
                pairGoes != pairCounted, "\(at): the pair is neither deleted nor counted, or both", failed: &failed)
            if losers.contains(3) { goes3 += 1 }
            if losers.contains(4) { goes4 += 1 } else { defers4 += 1 }
        }
        // Not vacuous: some dates defer, and some do not.
        #expect((goes3 > 100 && goes4 > 1_000 && defers4 > 1_000) || failed)
    }

    /// N2 of the first review: a run that deletes still counts a tie it cannot resolve. Two rows with a `nil` token of
    /// a smaller `instanceID` and a later row: the later row goes, and the group is counted as tied in the same run.
    @Test func aRunThatDeletesCountsTheTieItLeaves() {
        let rows = [
            Self.row(1, instance: 1, token: nil), Self.row(2, instance: 1, token: nil),
            Self.row(3, instance: 2, token: nil),
        ]
        for order in DedupeFixture.permutations(rows) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan == DedupePlan([.delete(loser: 3, keeper: 1)]))
            #expect(outcome.counts == DedupeCounts(tiedGroups: 1))
        }
        // A group that ends as one row is counted nowhere.
        #expect(DedupePlanner.plan([Self.row(1, token: 1), Self.row(2, token: 2)]).counts.isZero)
    }

    // MARK: 4. Order independence

    /// Test 4. The plan, and what it defers, are identical for every permutation of the input.
    @Test func thePlanIsTheSameForEveryOrderOfTheInput() {
        // A second group, so the order of the groups is part of what is compared.
        let second = uuid(501)
        let rows =
            Self.richGroup + [
                DedupeFixture.row(6, instance: 1, token: nil, group: second),
                DedupeFixture.row(7, instance: 2, token: nil, group: second),
            ]
        let reference = DedupePlanner.plan(rows)
        #expect(reference.plan.operations.count >= 3)
        var failed = false
        for order in DedupeFixture.permutations(rows) {
            expectOnce(
                DedupePlanner.plan(order) == reference, "the plan differs for the order \(order.map(\.key))",
                failed: &failed)
        }
    }

    // MARK: 5. B9, the keeper

    /// Test 5, the chain. m ≺ K ≺ L: one plan deletes K and L, **both with keeper m**, and D1 to D5 hold on the result.
    @Test func aChainNamesTheMinimalRowAsKeeperOfEveryLoser() {
        let rows = [Self.row(1, token: 1), Self.row(2, token: 2), Self.row(3, token: 3)]
        for order in DedupeFixture.permutations(rows) {
            let plan = DedupePlanner.plan(order).plan
            #expect(plan == DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]))
            let after = plan.apply(to: rows)
            #expect(after.rows.map(\.key) == [1])
            #expect(DedupeInvariants.violations(before: rows, plan: plan, after: after.rows).isEmpty)
        }
    }

    /// Test 5, the tied position. Two rows with a `nil` token of a smaller `instanceID`, then L: L is deleted only if it
    /// passes against both, and the keeper does not change with the input order.
    @Test func aTiedMinimalPositionNeedsEveryConditionAgainstEveryTiedRow() {
        let tied = [Self.row(1, instance: 1, token: nil), Self.row(2, instance: 1, token: nil)]
        let loser = Self.row(3, instance: 2, token: nil)
        for order in DedupeFixture.permutations(tied + [loser]) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan == DedupePlan([.delete(loser: 3, keeper: 1)]), "the keeper flipped")
        }
        // L conflicts with the second tied row only: not deleted, and counted as tied.
        let conflicting = [tied[0], Self.row(2, instance: 1, token: nil) { $0.title = "Mahnung" }, loser]
        for order in DedupeFixture.permutations(conflicting) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan.isEmpty)
            #expect(outcome.deferrals == [.tied: [DedupeFixture.group]])
            #expect(outcome.counts == DedupeCounts(tiedGroups: 1))
        }
        // With a single minimal row before L the reason is the condition's own.
        let single = DedupePlanner.plan([conflicting[1], loser])
        #expect(single.deferrals == [.conflict: [DedupeFixture.group]])
    }

    /// Test 5, a tied position of a token and a `nil` of one `instanceID` (unordered with each other, both minimal).
    @Test func aNilAndATokenOfOneInstanceAreTiedMinimalRows() {
        let rows = [
            Self.row(1, instance: 1, token: nil), Self.row(2, instance: 1, token: 5),
            Self.row(3, instance: 2, token: 1),
        ]
        for order in DedupeFixture.permutations(rows) {
            // Both rows of instance 1 precede the row of instance 2, and nothing precedes them.
            #expect(DedupePlanner.plan(order).plan == DedupePlan([.delete(loser: 3, keeper: 2)]))
        }
    }

    // MARK: 6. Tied minimal rows

    /// Test 6. Two rows with a `nil` token, or equal tokens, and no other row: no operation, `tiedGroups` counted.
    @Test func rowsThatCannotBeOrderedAreNeverDeleted() {
        for rows in [
            [Self.row(1, token: nil), Self.row(2, token: nil)], [Self.row(1, token: 4), Self.row(2, token: 4)],
            [Self.row(1, token: nil), Self.row(2, token: nil), Self.row(3, token: nil)],
            [Self.row(1, token: 2), Self.row(2, token: nil), Self.row(3, token: 2)],
        ] {
            for order in DedupeFixture.permutations(rows) {
                let outcome = DedupePlanner.plan(order)
                #expect(outcome.plan.isEmpty)
                #expect(outcome.counts == DedupeCounts(tiedGroups: 1))
            }
        }
    }

    /// A group of one row, and rows of other groups, are nothing to plan or count.
    @Test func aSingleRowAndSeparateGroupsAreLeftAlone() {
        let outcome = DedupePlanner.plan([
            Self.row(1, token: 1), DedupeFixture.row(2, token: 1, group: uuid(600)),
            DedupeFixture.row(3, token: nil, group: uuid(601)),
        ])
        #expect(outcome.plan.isEmpty)
        #expect(outcome.counts.isZero)
    }

    /// The groups are independent: the operations come in the order of the group's `id`, then of the loser's key.
    @Test func severalGroupsGiveTheirOperationsInAFixedOrder() {
        let high = uuid(700)
        let low = uuid(699)
        let rows = [
            DedupeFixture.row(11, token: 1, group: high), DedupeFixture.row(12, token: 2, group: high),
            DedupeFixture.row(21, token: 1, group: low), DedupeFixture.row(22, token: 2, group: low),
        ]
        #expect(
            DedupePlanner.plan(rows.reversed()).plan
                == DedupePlan([.delete(loser: 22, keeper: 21), .delete(loser: 12, keeper: 11)]))
    }
}
