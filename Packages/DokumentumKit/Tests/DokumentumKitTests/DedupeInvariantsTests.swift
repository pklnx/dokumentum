import DokumentumKit
import Foundation
import Testing

/// `DedupeInvariants` (#32, part 2, pklnx/dokumentum-legacy#336): D1 to D5 on a before state, a plan and an after state. A good plan, the
/// planner's own, breaks none; hand-built bad plans each break the invariant they should.
struct DedupeInvariantsTests {
    typealias Row = DedupeRow
    typealias Plan = DedupePlan<Int>

    static func row(_ key: Int, instance: Int = 1, token: Int?, _ edit: (inout Row) -> Void = { _ in }) -> Row {
        DedupeFixture.row(key, instance: instance, token: token, edit)
    }

    /// `after` with the rows of `keys` removed: what a store that applied the deletes holds.
    static func removing(_ keys: [Int], from rows: [Row]) -> [Row] {
        rows.filter { !keys.contains($0.key) }
    }

    static func invariants(_ violations: [DedupeInvariantViolation]) -> Set<DedupeInvariantViolation.Invariant> {
        Set(violations.map(\.invariant))
    }

    /// The planner's own plans break nothing, and so do a chain's and a tied position's.
    @Test func thePlannersPlansBreakNoInvariant() {
        for rows in [
            [Self.row(1, token: 1), Self.row(2, token: 2)],
            [Self.row(1, token: 1), Self.row(2, token: 2), Self.row(3, token: 3)],
            [Self.row(1, token: nil), Self.row(2, token: nil), Self.row(3, instance: 2, token: nil)],
            DedupePlannerTests.richGroup,
        ] {
            let plan = DedupePlanner.plan(rows).plan
            let after = plan.apply(to: rows).rows
            #expect(DedupeInvariants.violations(before: rows, plan: plan, after: after).isEmpty)
        }
        // A delete in a group, and a change that is none: an empty plan on equal states.
        let rows = [Self.row(1, token: 1), Self.row(2, token: 2)]
        #expect(DedupeInvariants.violations(before: rows, plan: Plan(), after: rows).isEmpty)
    }

    /// A delete with no operation that names a keeper is a violation: D1.
    @Test func aDeleteWithoutAKeeperBreaksD1() {
        let rows = [Self.row(1, token: 1), Self.row(2, token: 2)]
        let found = DedupeInvariants.violations(before: rows, plan: Plan(), after: Self.removing([2], from: rows))
        #expect(Self.invariants(found).contains(.d1))
    }

    /// A keeper that is not there before, is of another group, does not precede the loser or is gone after: D1.
    @Test func aKeeperThatIsNotAPrecedingRowThatSurvivesBreaksD1() {
        let rows = [Self.row(1, token: 1), Self.row(2, token: 2), Self.row(3, token: 3)]
        // Keeper 3 does not precede 2.
        var found = DedupeInvariants.violations(
            before: rows, plan: Plan([.delete(loser: 2, keeper: 3)]), after: Self.removing([2], from: rows))
        #expect(found.contains { $0.invariant == .d1 && $0.detail.contains("does not precede") })
        // A keeper that is deleted too: the chain the keeper rule forbids.
        found = DedupeInvariants.violations(
            before: rows, plan: Plan([.delete(loser: 3, keeper: 2), .delete(loser: 2, keeper: 1)]),
            after: Self.removing([2, 3], from: rows))
        #expect(found.contains { $0.invariant == .d1 && $0.detail.contains("not present after") })
        #expect(found.contains { $0.invariant == .d2 && $0.detail.contains("not a minimal row") })
        // A keeper of another group, and one that does not exist.
        let other = DedupeFixture.row(9, token: 1, group: uuid(600))
        found = DedupeInvariants.violations(
            before: rows + [other], plan: Plan([.delete(loser: 2, keeper: 9)]),
            after: Self.removing([2], from: rows + [other]))
        #expect(Self.invariants(found).contains(.d1))
        found = DedupeInvariants.violations(
            before: rows, plan: Plan([.delete(loser: 2, keeper: 77)]), after: Self.removing([2], from: rows))
        #expect(Self.invariants(found).contains(.d1))
    }

    /// A minimal row deleted: D2 (and no keeper can precede it: D1).
    @Test func aDeletedMinimalRowBreaksD2() {
        let rows = [Self.row(1, token: 1), Self.row(2, token: 2)]
        let found = DedupeInvariants.violations(
            before: rows, plan: Plan([.delete(loser: 1, keeper: 2)]), after: Self.removing([1], from: rows))
        #expect(Self.invariants(found).contains(.d2))
        // Two rows that cannot be ordered: both minimal, neither may go.
        let tied = [Self.row(1, token: nil), Self.row(2, token: nil)]
        let both = DedupeInvariants.violations(
            before: tied, plan: Plan([.delete(loser: 2, keeper: 1)]), after: Self.removing([2], from: tied))
        #expect(Self.invariants(both).contains(.d2))
    }

    /// Rows outside the named groups, and a keeper, must not change; nothing may appear.
    @Test func aChangeOutsideTheNamedGroupsBreaksD3() {
        let outside = DedupeFixture.row(9, token: 1, group: uuid(600))
        let rows = [Self.row(1, token: 1), Self.row(2, token: 2), outside]
        let plan = Plan([.delete(loser: 2, keeper: 1)])
        let after = Self.removing([2], from: rows)
        #expect(DedupeInvariants.violations(before: rows, plan: plan, after: after).isEmpty)

        var changed = after
        changed[1].title = "edited"
        #expect(Self.invariants(DedupeInvariants.violations(before: rows, plan: plan, after: changed)) == [.d3])
        let gone = Self.removing([2, 9], from: rows)
        #expect(Self.invariants(DedupeInvariants.violations(before: rows, plan: plan, after: gone)).contains(.d3))
        var keeperChanged = after
        keeperChanged[0].tags = [uuid(5)]
        #expect(
            DedupeInvariants.violations(before: rows, plan: plan, after: keeperChanged)
                .contains { $0.invariant == .d3 && $0.detail.contains("keeper") })
        #expect(
            Self.invariants(
                DedupeInvariants.violations(before: rows, plan: plan, after: after + [Self.row(5, token: 3)]))
                == [.d3])
    }

    /// A loser that holds a tag, a blob kind, a non-default field, another file name or source, or a processing result its
    /// keeper lacks: D4.
    @Test func aLossyLoserBreaksD4() {
        let cases: [(String, (inout Row) -> Void, (inout Row) -> Void)] = [
            ("a tag", { _ in }, { $0.tags = [uuid(5)] }),
            ("a blob kind", { $0.linkedBlobs = [.file, .text] }, { _ in }),
            ("a field", { _ in }, { $0.notes = "mine" }),
            ("another file name", { _ in }, { $0.originalFileName = "Scan 12.pdf" }),
            ("another source", { $0.sourceRaw = "scan" }, { _ in }),
            (
                "a processing result",
                {
                    $0.processingStateRaw = "pending"
                    $0.textSourceRaw = ""
                },
                {
                    $0.processingStateRaw = "done"
                    $0.textSourceRaw = "vision"
                    $0.pageCount = 3
                }
            ),
            (
                "a processing result of another size", { $0.fileSize = 900 },
                {
                    $0.textSourceRaw = "pdfText"
                    $0.fileSize = 1_000
                }
            ),
        ]
        for (name, keeper, loser) in cases {
            let rows = [Self.row(1, token: 1, keeper), Self.row(2, token: 2, loser)]
            let plan = Plan([.delete(loser: 2, keeper: 1)])
            let found = DedupeInvariants.violations(before: rows, plan: plan, after: Self.removing([2], from: rows))
            #expect(found.contains { $0.invariant == .d4 }, "\(name)")
        }
    }

    /// A processing result dropped, in the words of B10: L processed to `done` with OCR text, K still pending.
    @Test func aDroppedProcessingResultBreaksD4() {
        let rows = [
            Self.row(1, token: 1) {
                $0.processingStateRaw = "pending"
                $0.textSourceRaw = ""
                $0.pageCount = 0
            },
            Self.row(2, token: 2) {
                $0.processingStateRaw = "done"
                $0.textSourceRaw = "vision"
                $0.pageCount = 3
            },
        ]
        let found = DedupeInvariants.violations(
            before: rows, plan: Plan([.delete(loser: 2, keeper: 1)]), after: Self.removing([2], from: rows))
        #expect(found.contains { $0.invariant == .d4 && $0.detail.contains("processing result") })
    }

    /// One pair per deferral state, in the invariants' words: K, L, and the state D5 names. Each pair meets every other
    /// condition, so the state is the only reason to keep L.
    static var deferralStates: [(String, (inout Row) -> Void, (inout Row) -> Void)] {
        let day = DedupeFixture.epoch
        let rest: (inout Row) -> Void = {
            $0.processingStateRaw = "processing"
            $0.textSourceRaw = ""
        }
        let unknown: (inout Row) -> Void = {
            $0.processingStateRaw = "v9"
            $0.textSourceRaw = ""
        }
        let noBytes: (inout Row) -> Void = { $0.fileSize = 0 }
        return [
            ("inconsistent", { _ in }, { $0.contentHash = "other" }),
            // Another import of the same bytes: another file name, or another source (#38, question 2).
            ("inconsistent", { _ in }, { $0.originalFileName = "Scan 12.pdf" }),
            ("inconsistent", { _ in }, { $0.sourceRaw = "scan" }),
            ("incomplete", { _ in }, { $0.linkedBlobs = [.thumbnail, .text] }),
            // A file of size 0 on both rows: linked, and with nothing in it.
            ("incomplete", noBytes, noBytes),
            ("conflict", { _ in }, { $0.title = "other" }),
            ("trash", { $0.deletedAt = day }, { _ in }),
            ("trash", { $0.deletedAt = day }, { $0.deletedAt = day.addingTimeInterval(60) }),
            ("processing", { _ in }, rest),
            // A processing state this build does not know: a newer build may be working on it.
            ("processing", { _ in }, unknown),
            ("dangling reference", { _ in }, { $0.hasDanglingReference = true }),
        ]
    }

    /// A delete from a group in a deferral state: D5, one state at a time. The wording is per row: the other rows of
    /// the group are not part of it.
    @Test func aDeleteInADeferralStateBreaksD5() {
        for (name, keeper, loser) in Self.deferralStates {
            let rows = [Self.row(1, token: 1, keeper), Self.row(2, token: 2, loser)]
            let found = DedupeInvariants.violations(
                before: rows, plan: Plan([.delete(loser: 2, keeper: 1)]), after: Self.removing([2], from: rows))
            #expect(found.contains { $0.invariant == .d5 && $0.detail.contains(name) }, "\(name)")
        }
    }

    /// The same states through the planner: it defers every one, so its plan breaks no invariant. This is the test
    /// that fails when a condition of the planner is weakened, since the invariants hold the conditions in their own
    /// words: a planner that deletes a pair of files of size 0, or a loser in an unknown state, is reported.
    @Test func thePlannerDefersEveryStateTheInvariantsForbid() {
        for (name, keeper, loser) in Self.deferralStates {
            let rows = [Self.row(1, token: 1, keeper), Self.row(2, token: 2, loser)]
            let outcome = DedupePlanner.plan(rows)
            let after = outcome.plan.apply(to: rows).rows
            let found = DedupeInvariants.violations(before: rows, plan: outcome.plan, after: after)
            #expect(found.isEmpty, "\(name): \(found)")
            #expect(outcome.plan.isEmpty, "\(name)")
        }
    }

    /// The shown copy through the planner: the first reviewer's probe (K holds a tag, the favorite, notes and a serial
    /// number; L is at the defaults and was modified last) is deferred, so the plan breaks no invariant. A planner
    /// without the rule would delete L, and the invariants, which hold the rule in their own words, would report it.
    @Test func thePlannerKeepsTheShownCopyAndTheInvariantsAgree() {
        let probe = DedupeFixture.pair(
            keeper: {
                $0.tags = [uuid(71)]
                $0.isFavorite = true
                $0.notes = "mine"
                $0.archiveSerialNumber = 42
            }, loser: { $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(60) })
        for rows in [probe, probe.reversed()] {
            let outcome = DedupePlanner.plan(rows)
            #expect(outcome.plan.isEmpty)
            let after = outcome.plan.apply(to: rows).rows
            #expect(DedupeInvariants.violations(before: rows, plan: outcome.plan, after: after).isEmpty)
        }
        // Only the tag removed.
        let tagged = DedupeFixture.pair(
            keeper: { $0.tags = [uuid(71)] }, loser: { $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(60) })
        let outcome = DedupePlanner.plan(tagged)
        #expect(outcome.plan.isEmpty)
        #expect(
            DedupeInvariants.violations(before: tagged, plan: outcome.plan, after: outcome.plan.apply(to: tagged).rows)
                .isEmpty)
    }

    /// One row of a group may be deleted while another row of it is deferred: D5 judges each deleted row alone.
    @Test func aGroupMayLoseOneRowWhileAnotherIsDeferred() {
        let rows = [
            Self.row(1, token: 1), Self.row(2, token: 2), Self.row(3, token: 3) { $0.title = "other" },
        ]
        let outcome = DedupePlanner.plan(rows)
        #expect(outcome.plan == DedupePlan([.delete(loser: 2, keeper: 1)]))
        #expect(outcome.deferrals == [.conflict: [DedupeFixture.group]])
        let after = outcome.plan.apply(to: rows).rows
        #expect(DedupeInvariants.violations(before: rows, plan: outcome.plan, after: after).isEmpty)
    }

    /// Tied minimal rows before the loser: a delete is judged against every one of them (D5, tied).
    @Test func aDeleteThatFailsAgainstOneTiedRowBreaksD5() {
        let rows = [
            Self.row(1, instance: 1, token: nil), Self.row(2, instance: 1, token: nil) { $0.title = "other" },
            Self.row(3, instance: 2, token: nil),
        ]
        let found = DedupeInvariants.violations(
            before: rows, plan: Plan([.delete(loser: 3, keeper: 1)]), after: Self.removing([3], from: rows))
        #expect(found.contains { $0.invariant == .d5 && $0.detail.contains("tied") })
    }

    // MARK: The date direction of the reader's view (open point 3 of pklnx/dokumentum-legacy#355, second review N1)

    /// The trash date of the pair below; K's is an hour later or an hour earlier.
    static let trashed = DedupeFixture.epoch.addingTimeInterval(86_400)

    /// The messages that come from the check of what a reader may show before and after the whole plan (not from the
    /// pair checks, which read the dates in their own order).
    static func readerViewLosses(_ violations: [DedupeInvariantViolation]) -> [DedupeInvariantViolation] {
        violations.filter {
            $0.invariant == .d4
                && ($0.detail.contains("after the plan a reader may show") || $0.detail.contains("the entry of"))
        }
    }

    /// K (instance 1) and L, trashed, L edited later so a reader shows it. `loserInstance` 1 leaves a row of L's entry
    /// (the entry stays), 2 leaves none (the entry is gone). K is trashed `offset` seconds after L.
    static func trashedPair(loserInstance: Int, keeperTrashedAfter offset: TimeInterval) -> [Row] {
        [
            Self.row(1, token: 1) {
                $0.deletedAt = trashed.addingTimeInterval(offset)
                $0.modifiedAt = DedupeFixture.epoch
            },
            Self.row(2, instance: loserInstance, token: 2) {
                $0.deletedAt = trashed
                $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(60)
            },
        ]
    }

    /// "K trashed an hour later than L, L goes" keeps L's document in the Trash at least as long: a valid plan, no
    /// violation, for both shapes. `readerViewLoss` hands `differingFields` the row that was shown first and the row that
    /// is shown now: swapped, the later date reads as "leaves the Trash sooner" and the plan is rejected (the
    /// property tests do not see it; only this test does).
    @Test func aKeeperTrashedLaterThanTheLoserIsNoViolation() {
        for instance in [1, 2] {
            let rows = Self.trashedPair(loserInstance: instance, keeperTrashedAfter: 3_600)
            let plan = Plan([.delete(loser: 2, keeper: 1)])
            let found = DedupeInvariants.violations(
                before: rows, plan: plan, after: Self.removing([2], from: rows))
            #expect(found.isEmpty, "loser in instance \(instance): \(found)")
        }
    }

    /// The opposite case: K trashed an hour **earlier** than L, and L goes. The document would leave the Trash an hour
    /// sooner, and the check of the reader's view says so, in both shapes (the planner never makes this plan: condition 5).
    @Test func aKeeperTrashedEarlierThanTheLoserIsReportedByTheReaderView() {
        for instance in [1, 2] {
            let rows = Self.trashedPair(loserInstance: instance, keeperTrashedAfter: -3_600)
            let plan = Plan([.delete(loser: 2, keeper: 1)])
            let found = DedupeInvariants.violations(
                before: rows, plan: plan, after: Self.removing([2], from: rows))
            #expect(!Self.readerViewLosses(found).isEmpty, "loser in instance \(instance): \(found)")
            // The entry that is gone names the field; the entry that stays names the row now shown.
            if instance == 2 { #expect(Self.readerViewLosses(found).allSatisfy { $0.detail.contains("deletedAt") }) }
        }
        // The planner defers it, so its own plan breaks nothing.
        let rows = Self.trashedPair(loserInstance: 1, keeperTrashedAfter: -3_600)
        #expect(DedupePlanner.plan(rows).plan.isEmpty)
    }

    /// D4's trash clause of the keepers' `instanceID` (pklnx/dokumentum-legacy#388): k (instance 1, token 1), a (instance 1, token 3, of
    /// another source and edited last, so shown, and deferred at condition 1, so it stays) and t (instance 2) are
    /// trashed at one date; w′ (instance 1, token 2, being processed, so it stays) was trashed an hour earlier. A plan
    /// that deletes t breaks only that clause: a reader shows a for the entry after it, which shows what t showed, but
    /// where another plan deletes a, a reader shows w′ and the entry leaves the Trash an hour sooner. The same plan with
    /// w′ trashed at t's date is no violation. The planner defers t in the first case and deletes it in the second;
    /// because a stays and is shown, only 4c's trash clause defers t there (without it, the planner deletes t in both;
    /// N1 of the first and N5 of the second review of pklnx/dokumentum-legacy#401).
    @Test func aRowOfTheKeepersInstanceTrashedEarlierBreaksD4() {
        let trashed = DedupeFixture.epoch.addingTimeInterval(86_400)
        func rows(earlier: Bool) -> [Row] {
            [
                Self.row(1, token: 1) { $0.deletedAt = trashed },
                Self.row(2, token: 2) {
                    $0.deletedAt = trashed.addingTimeInterval(earlier ? -3_600 : 0)
                    $0.processingStateRaw = "processing"
                    $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(30)
                },
                Self.row(4, token: 3) {
                    $0.deletedAt = trashed
                    $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(60)
                    $0.sourceRaw = "scan"
                },
                Self.row(3, instance: 2, token: 1) { $0.deletedAt = trashed },
            ]
        }
        let plan = Plan([.delete(loser: 3, keeper: 1)])
        let found = DedupeInvariants.violations(
            before: rows(earlier: true), plan: plan, after: Self.removing([3], from: rows(earlier: true)))
        #expect(found.count == 1, "\(found)")
        #expect(found.allSatisfy { $0.invariant == .d4 && $0.detail.hasSuffix("was trashed earlier") }, "\(found)")
        #expect(
            DedupeInvariants.violations(
                before: rows(earlier: false), plan: plan, after: Self.removing([3], from: rows(earlier: false))
            ).isEmpty)
        #expect(DedupePlanner.plan(rows(earlier: true)).plan.isEmpty)
        #expect(DedupePlanner.plan(rows(earlier: false)).plan.operations == [.delete(loser: 3, keeper: 1)])
    }

    /// D4's trash clause reads the rows of the keeper's `instanceID` that are **left** after the plan, not those
    /// before it (N1 of the second review of pklnx/dokumentum-legacy#401): k (instance 1, token 1) and t (instance 2) are trashed at one
    /// date, r (instance 1, token 2) an hour earlier. The planner deletes r and t, and no row trashed earlier is left
    /// beside k, so the plan breaks nothing. Counter-proof: D4 reading the keeper's `instanceID` before the plan
    /// reports t.
    @Test func aRowOfTheKeepersInstanceTrashedEarlierThatThePlanDeletesIsNoViolation() {
        let trashed = DedupeFixture.epoch.addingTimeInterval(86_400)
        let rows = [
            Self.row(1, token: 1) { $0.deletedAt = trashed },
            Self.row(2, token: 2) { $0.deletedAt = trashed.addingTimeInterval(-3_600) },
            Self.row(3, instance: 2, token: 1) { $0.deletedAt = trashed },
        ]
        let plan = DedupePlanner.plan(rows).plan
        #expect(Set(plan.operations) == [.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)])
        let found = DedupeInvariants.violations(before: rows, plan: plan, after: Self.removing([2, 3], from: rows))
        #expect(found.isEmpty, "\(found)")
    }
}
