import DokumentumKit
import Foundation
import Testing

/// The copy that is shown is protected (#32, part 2, pklnx/dokumentum-legacy#336; the maintainer's rule on B1 of the first review of pklnx/dokumentum-legacy#355).
/// If L differs from its keeper K in a user field or in its tags and a reader may show L over K (`CopyOrder.pick`: the
/// copy edited last), the pair is deferred as a conflict: what the user removed on L would come back from K. If K is
/// the copy that is shown, L may go as before. Dates never change which row is the keeper, and they may decide whether a
/// pair is deferred. Each test has
/// its opposite (K modified later, or the dates equal), and each has a counter-proof: remove the rule and it fails.
struct DedupeShownCopyTests {
    typealias Row = DedupeRow
    static let group = DedupeFixture.group
    static let later = DedupeFixture.epoch.addingTimeInterval(60)

    /// What the first reviewer's probe gave K: a tag, favorite, notes, a serial number, a correspondent, a deadline.
    static func filled(_ row: inout Row) {
        row.tags = [uuid(71)]
        row.isFavorite = true
        row.notes = "mine"
        row.archiveSerialNumber = 42
        row.correspondent = uuid(81)
        row.deadlineDay = "2026-12-01"
        row.deadlineLabel = "Pay"
    }

    static func plan(
        keeper: (inout Row) -> Void = { _ in }, loser: (inout Row) -> Void = { _ in }
    ) -> DedupeOutcome<Int> {
        DedupePlanner.plan(DedupeFixture.pair(keeper: keeper, loser: loser))
    }

    static func expectGoes(
        keeper: (inout Row) -> Void = { _ in }, loser: (inout Row) -> Void = { _ in }, _ name: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let outcome = plan(keeper: keeper, loser: loser)
        #expect(
            outcome.plan == DedupePlan([.delete(loser: 2, keeper: 1)]), Comment(rawValue: name),
            sourceLocation: sourceLocation)
        #expect(outcome.counts.isZero, Comment(rawValue: name), sourceLocation: sourceLocation)
    }

    static func expectDeferred(
        keeper: (inout Row) -> Void = { _ in }, loser: (inout Row) -> Void = { _ in }, _ name: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let outcome = plan(keeper: keeper, loser: loser)
        #expect(outcome.plan.isEmpty, Comment(rawValue: name), sourceLocation: sourceLocation)
        #expect(
            outcome.deferrals == [.conflict: [group]], Comment(rawValue: name), sourceLocation: sourceLocation)
        #expect(
            outcome.counts == DedupeCounts(deferredConflict: 1), Comment(rawValue: name),
            sourceLocation: sourceLocation)
    }

    /// The first reviewer's probe: K (token 1) holds a tag, the favorite, notes, serial 42, a correspondent and a
    /// deadline; L (token 2) is at the defaults and was modified 60 s later, so L is the copy shown. No delete.
    @Test func theCopyEditedLastIsNotDeletedWhenItDiffersFromTheKeeper() {
        Self.expectDeferred(keeper: Self.filled, loser: { $0.modifiedAt = Self.later }, "L shown, at the defaults")
        // The same pair with K modified later: K is shown, and L goes.
        Self.expectGoes(
            keeper: {
                Self.filled(&$0)
                $0.modifiedAt = Self.later
            }, "K shown")
        // Equal dates: the smaller token of one instance is shown, which is K.
        Self.expectGoes(keeper: Self.filled, "equal dates")
    }

    /// Each field of the editor's write set, alone: K holds a value, L is at its default and is shown.
    @Test func eachRemovedFieldOnTheShownCopyDefers() {
        let day = DedupeFixture.epoch.addingTimeInterval(86_400)
        let fields: [(String, (inout Row) -> Void)] = [
            ("isInbox", { $0.isInbox = false }), ("correspondent", { $0.correspondent = uuid(81) }),
            ("documentType", { $0.documentType = uuid(82) }), ("notes", { $0.notes = "x" }),
            ("isFavorite", { $0.isFavorite = true }), ("deadlineDay", { $0.deadlineDay = "2026-12-01" }),
            ("deadlineLabel", { $0.deadlineLabel = "Pay" }), ("deadlineSetAt", { $0.deadlineSetAt = day }),
            ("deadlineDoneAt", { $0.deadlineDoneAt = day }),
            ("deadlineDismissedDay", { $0.deadlineDismissedDay = "2026-01-01" }),
            ("archiveSerialNumber", { $0.archiveSerialNumber = 7 }),
        ]
        for (name, field) in fields {
            Self.expectDeferred(keeper: field, loser: { $0.modifiedAt = Self.later }, "\(name): L shown")
            Self.expectGoes(
                keeper: {
                    field(&$0)
                    $0.modifiedAt = Self.later
                }, "\(name): K shown")
            Self.expectGoes(keeper: field, "\(name): equal dates")
        }
    }

    /// A tag removed on the shown copy: K holds one, or two of which L keeps one (a subset, which the tag condition
    /// alone lets go).
    @Test func aTagRemovedOnTheShownCopyDefers() {
        let (a, b) = (uuid(71), uuid(72))
        Self.expectDeferred(keeper: { $0.tags = [a] }, loser: { $0.modifiedAt = Self.later }, "K has one, L none")
        Self.expectDeferred(
            keeper: { $0.tags = [a, b] },
            loser: {
                $0.tags = [a]
                $0.modifiedAt = Self.later
            }, "a subset")
        Self.expectGoes(keeper: { $0.tags = [a] }, "no tag, equal dates")
        Self.expectGoes(
            keeper: {
                $0.tags = [a, b]
                $0.modifiedAt = Self.later
            }, loser: { $0.tags = [a] }, "K shown")
    }

    /// Nothing differs: the shown copy goes, whatever the dates (it is the same data).
    @Test func aShownCopyThatEqualsTheKeeperIsDeleted() {
        Self.expectGoes(loser: { $0.modifiedAt = Self.later }, "defaults, L shown")
        let same: (inout Row) -> Void = { Self.filled(&$0) }
        Self.expectGoes(
            keeper: same,
            loser: {
                same(&$0)
                $0.modifiedAt = Self.later
            }, "equal values, L shown")
        // A date alone is not user data.
        Self.expectGoes(loser: { $0.createdAt = Self.later }, "createdAt differs")
    }

    /// The pick reads whole milliseconds: a later `modifiedAt` within the same millisecond does not make L shown,
    /// and one millisecond later does.
    @Test func theShownCopyIsPickedByWholeMilliseconds() {
        let base = DedupeFixture.epoch
        Self.expectGoes(
            keeper: Self.filled, loser: { $0.modifiedAt = base.addingTimeInterval(0.000_3) }, "0.3 ms later")
        Self.expectDeferred(
            keeper: Self.filled, loser: { $0.modifiedAt = base.addingTimeInterval(0.001) }, "1 ms later")
    }

    /// Rows of two instances: L of the larger `instanceID` is shown when it was modified later; and an exact tie (no
    /// token on both, one millisecond) counts as shown, for every input order: which of two tied rows a reader shows
    /// depends on its fetch, and the plan must not.
    @Test func theRuleHoldsAcrossInstancesAndTies() {
        let keeper = DedupeFixture.row(1, instance: 1, token: nil, Self.filled)
        let loser = DedupeFixture.row(2, instance: 2, token: nil)
        for order in DedupeFixture.permutations([keeper, loser]) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan.isEmpty, "a tie")
            #expect(outcome.deferrals == [.conflict: [Self.group]], "a tie")
        }
        // L is the only row of instance 2 and K differs: a reader lists instance 2 beside K whatever the dates, so L
        // stays even where K was modified later (4c). Where K holds the same, L goes.
        var shownKeeper = keeper
        shownKeeper.modifiedAt = Self.later
        #expect(DedupePlanner.plan([shownKeeper, loser]).plan.isEmpty)
        var equalLoser = loser
        Self.filled(&equalLoser)
        #expect(DedupePlanner.plan([shownKeeper, equalLoser]).plan == DedupePlan([.delete(loser: 2, keeper: 1)]))
        var shownLoser = loser
        shownLoser.modifiedAt = Self.later
        #expect(DedupePlanner.plan([keeper, shownLoser]).plan.isEmpty)
        // A token on L only: a row with a token reads before one without, so L is shown at equal dates.
        let tokenLoser = DedupeFixture.row(2, instance: 2, token: 1)
        #expect(DedupePlanner.plan([keeper, tokenLoser]).plan.isEmpty)
    }

    /// Tied minimal rows before L: the rule is judged against every one of them. L equals one and differs from the
    /// other, and is shown over the other only.
    @Test func theShownCopyIsProtectedAgainstEveryTiedKeeper() {
        let first = DedupeFixture.row(1, instance: 1, token: nil) { $0.modifiedAt = Self.later }
        let second = DedupeFixture.row(2, instance: 1, token: nil, Self.filled)
        let loser = DedupeFixture.row(3, instance: 2, token: nil)
        for order in DedupeFixture.permutations([first, second, loser]) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan.isEmpty, "L is shown over `second` and differs from it")
            #expect(outcome.counts == DedupeCounts(tiedGroups: 1))
        }
        // `second` shown instead: L differs from it and is the only row of instance 2, so it still stays (4c).
        var shown = second
        shown.modifiedAt = Self.later
        #expect(DedupePlanner.plan([first, shown, loser]).plan.isEmpty)
        // Both tied keepers hold what L holds, and `second` is shown: L goes against both.
        let plainSecond = DedupeFixture.row(2, instance: 1, token: nil) { $0.modifiedAt = Self.later }
        let plainFirst = DedupeFixture.row(1, instance: 1, token: nil)
        #expect(
            DedupePlanner.plan([plainFirst, plainSecond, loser]).plan == DedupePlan([.delete(loser: 3, keeper: 1)]))
    }

    /// A chain m ≺ K ≺ L, every loser judged against m. K was modified last, so it is shown over m and differs from it:
    /// K stays. L was modified no later than m, so m is shown over it: L goes, with keeper m.
    @Test func theRuleAppliesToEveryLoserOfAChain() {
        let minimal = DedupeFixture.row(1, token: 1, Self.filled)
        let middle = DedupeFixture.row(2, token: 2) { $0.modifiedAt = Self.later }
        let last = DedupeFixture.row(3, token: 3)
        for order in DedupeFixture.permutations([minimal, middle, last]) {
            #expect(DedupePlanner.plan(order).plan == DedupePlan([.delete(loser: 3, keeper: 1)]))
        }
    }

    /// Where the plan deletes, no deleted row was shown over its keeper with other data, and none was the row shown for
    /// its `instanceID` while another row of it, or its keeper if it was the only one, held other data (the invariants
    /// say so in their own words). This is what the plan and the invariants rule out; it is not a claim about every
    /// view a reader can have.
    @Test func theInvariantsReportTheShownCopyDeleted() {
        let rows = DedupeFixture.pair(keeper: Self.filled, loser: { $0.modifiedAt = Self.later })
        let plan = DedupePlan<Int>([.delete(loser: 2, keeper: 1)])
        let found = DedupeInvariants.violations(before: rows, plan: plan, after: [rows[0]])
        #expect(found.contains { $0.invariant == .d4 && $0.detail.contains("shown") })
        // Each field of the probe is named.
        for name in ["tags", "isFavorite", "notes", "archiveSerialNumber", "correspondent", "deadlineDay"] {
            #expect(found.contains { $0.invariant == .d4 && $0.detail.hasSuffix("in \(name)") }, "\(name)")
        }
        // K shown, or equal data: no violation of that kind.
        let keeperShown = DedupeFixture.pair(keeper: {
            Self.filled(&$0)
            $0.modifiedAt = Self.later
        })
        #expect(
            DedupeInvariants.violations(before: keeperShown, plan: plan, after: [keeperShown[0]]).isEmpty)
        let equal = DedupeFixture.pair(loser: { $0.modifiedAt = Self.later })
        #expect(DedupeInvariants.violations(before: equal, plan: plan, after: [equal[0]]).isEmpty)
    }

    // MARK: shown per instanceID (4c; the second review of pklnx/dokumentum-legacy#355, B1)

    /// The second reviewer's probe (a): L is the only row of instance 2, at the defaults; K is instance 1, holds a tag
    /// and notes, and was modified later. A reader lists both instances, so deleting L would remove an instance entry
    /// that held what the user removed: no delete, whatever the dates. K equal to L: it goes.
    @Test func theOnlyRowOfAnInstanceStaysWhereItsKeeperDiffers() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1) {
            $0.tags = [uuid(71)]
            $0.notes = "mine"
            $0.modifiedAt = Self.later
        }
        let loser = DedupeFixture.row(2, instance: 2, token: 1)
        for order in DedupeFixture.permutations([keeper, loser]) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan.isEmpty)
            #expect(outcome.deferrals[.conflict] == [Self.group])
        }
        let same = DedupeFixture.row(1, instance: 1, token: 1) { $0.modifiedAt = Self.later }
        #expect(DedupePlanner.plan([same, loser]).plan == DedupePlan([.delete(loser: 2, keeper: 1)]))
    }

    /// Probe (c): m is instance 1 without a tag, X is instance 2 with tag T, L is instance 2 without one and the row
    /// shown (the user removed T on it). L equals m, but deleting it would show X, and T would be back. X holds more
    /// than L: deferred. Where X equals L, L goes.
    @Test func aRowShownForItsInstanceStaysWhileAnotherRowOfItDiffers() {
        let minimal = DedupeFixture.row(1, instance: 1, token: 1)
        let other = DedupeFixture.row(2, instance: 2, token: 1) { $0.tags = [uuid(71)] }
        let loser = DedupeFixture.row(3, instance: 2, token: 2) { $0.modifiedAt = Self.later }
        for order in DedupeFixture.permutations([minimal, other, loser]) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan.isEmpty)
            #expect(outcome.deferrals[.conflict] == [Self.group])
        }
        // X was modified later, so L is not the row shown: L goes (X, holding a tag, is deferred as lossy).
        var shownOther = other
        shownOther.modifiedAt = Self.later.addingTimeInterval(60)
        #expect(
            DedupePlanner.plan([minimal, shownOther, loser]).plan == DedupePlan([.delete(loser: 3, keeper: 1)]),
            "X is shown, L goes")
        var plainLoser = loser
        plainLoser.modifiedAt = DedupeFixture.epoch.addingTimeInterval(-60)
        #expect(
            DedupePlanner.plan([minimal, other, plainLoser]).plan == DedupePlan([.delete(loser: 3, keeper: 1)]),
            "L is not shown: it goes")
        // X equals L: nothing differs, L goes.
        let equalOther = DedupeFixture.row(2, instance: 2, token: 1)
        #expect(
            DedupePlanner.plan([minimal, equalOther, loser]).plan
                == DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]))
    }

    /// The first reviewer's m/X/L case: three copies of one `instanceID`. L is the pick, equals m, and X holds a tag.
    @Test func threeCopiesOfOneInstanceKeepTheShownRowWhileAnotherDiffers() {
        let minimal = DedupeFixture.row(1, token: 1)
        let other = DedupeFixture.row(2, token: 2) { $0.tags = [uuid(71)] }
        let loser = DedupeFixture.row(3, token: 3) { $0.modifiedAt = Self.later }
        for order in DedupeFixture.permutations([minimal, other, loser]) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan.isEmpty)
            #expect(outcome.deferrals[.conflict] == [Self.group])
        }
        // X equal to L, or L not the row shown: L goes.
        let equalOther = DedupeFixture.row(2, token: 2)
        #expect(
            DedupePlanner.plan([minimal, equalOther, loser]).plan
                == DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]))
        var plainLoser = loser
        plainLoser.modifiedAt = DedupeFixture.epoch
        #expect(DedupePlanner.plan([minimal, other, plainLoser]).plan == DedupePlan([.delete(loser: 3, keeper: 1)]))
    }

    /// Two rows of one `instanceID` with no token and the same date tie: neither reads before the other, so each may be
    /// the row shown, and a reader's fetch order decides. L stays where its tied sibling differs, in every input order.
    @Test func aTieBetweenRowsOfOneInstanceCountsAsShown() {
        let minimal = DedupeFixture.row(1, instance: 1, token: 1)
        let sibling = DedupeFixture.row(2, instance: 2, token: nil) { $0.tags = [uuid(71)] }
        let loser = DedupeFixture.row(3, instance: 2, token: nil)
        for order in DedupeFixture.permutations([minimal, sibling, loser]) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan.isEmpty)
            #expect(outcome.deferrals[.conflict] == [Self.group])
        }
    }

    /// Both reviews of pklnx/dokumentum-legacy#355, B1: an `instanceID` with several equal rows. K is instance 1, holds a tag and notes and was
    /// modified later. S and L are two equal rows of instance 2 at the defaults. The shown one (S, whose token is the
    /// smaller at equal dates) passes the sibling check because L equals it, and L passes because it is not shown; K was
    /// never compared, so both went and the entry of instance 2 was gone. Now S is deferred as a conflict (it differs
    /// from K), and L, which a reader does not show, goes: instance 2 keeps S. Where K is shown over both, only the
    /// shown row is held back, so one row of the entry always stays.
    @Test func anInstanceWithSeveralEqualRowsKeepsItsShownRow() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1) {
            $0.tags = [uuid(71)]
            $0.notes = "mine"
            $0.modifiedAt = Self.later
        }
        let shown = DedupeFixture.row(2, instance: 2, token: 1)
        let loser = DedupeFixture.row(3, instance: 2, token: 2)
        for order in DedupeFixture.permutations([keeper, shown, loser]) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan == DedupePlan([.delete(loser: 3, keeper: 1)]), "S stays, L goes")
            #expect(outcome.deferrals[.conflict] == [Self.group])
            #expect(!outcome.plan.operations.contains { $0.loser == 2 }, "the shown row never goes")
        }
        // The plan that deletes both rows (what the planner did before) is reported by D4: S was shown and K differs.
        let both = DedupeInvariants.violations(
            before: [keeper, shown, loser],
            plan: DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]), after: [keeper])
        #expect(both.contains { $0.invariant == .d4 && $0.detail.contains("shown for its instance") })
        // K equals them: both go (nothing is lost).
        let equal = DedupeFixture.row(1, instance: 1, token: 1) { $0.modifiedAt = Self.later }
        #expect(
            DedupePlanner.plan([equal, shown, loser]).plan
                == DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]))
    }

    /// Three rows of instance 2, two without a token: with no token on any, all three tie at equal dates and each may be
    /// the row shown, so none goes. With a token on one, that one is shown and held back, and the two without go.
    @Test func threeRowsOfAnInstanceKeepAShownRowWhereKeeperDiffers() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1) {
            $0.tags = [uuid(71)]
            $0.modifiedAt = Self.later
        }
        let bare = (2...4).map { DedupeFixture.row($0, instance: 2, token: nil) }
        for order in DedupeFixture.permutations([keeper] + bare) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan.isEmpty, "all three tie as shown")
            #expect(outcome.deferrals[.conflict] == [Self.group])
        }
        let withToken = [keeper, bare[0], bare[1], DedupeFixture.row(4, instance: 2, token: 1)]
        for order in DedupeFixture.permutations(withToken) {
            let outcome = DedupePlanner.plan(order)
            #expect(
                outcome.plan == DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]),
                "the row with a token is shown and stays")
            #expect(outcome.deferrals[.conflict] == [Self.group])
        }
    }

    /// The first review's tied-keeper probe: k1 and k2 tie (instance 1, no token), k2 holds a tag and was modified later,
    /// and L is the only row of instance 2. The planner defers (L differs from k2); a hand-built plan "delete L, keeper
    /// k1" is reported by D4, because it judges L against every keeper before it.
    @Test func theInvariantsJudgeTheRowShownAgainstEveryTiedKeeper() {
        let first = DedupeFixture.row(1, instance: 1, token: nil)
        let second = DedupeFixture.row(2, instance: 1, token: nil) {
            $0.tags = [uuid(71)]
            $0.modifiedAt = Self.later
        }
        let loser = DedupeFixture.row(3, instance: 2, token: nil)
        let rows = [first, second, loser]
        #expect(DedupePlanner.plan(rows).plan.isEmpty)
        let found = DedupeInvariants.violations(
            before: rows, plan: DedupePlan([.delete(loser: 3, keeper: 1)]), after: [first, second])
        #expect(
            found.contains {
                $0.invariant == .d4 && $0.detail.contains("shown for its instance") && $0.detail.hasSuffix("in tags")
            })
    }

    /// A tie inside one `instanceID` counts as shown in D4 too: S and L have no token and the same date, S holds a tag,
    /// K (instance 1) equals L. A plan that deletes L is reported: a reader may show L, and S would show the tag again.
    @Test func theInvariantsCountATieInsideOneInstanceAsShown() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1)
        let sibling = DedupeFixture.row(2, instance: 2, token: nil) { $0.tags = [uuid(71)] }
        let loser = DedupeFixture.row(3, instance: 2, token: nil)
        let rows = [keeper, sibling, loser]
        let found = DedupeInvariants.violations(
            before: rows, plan: DedupePlan([.delete(loser: 3, keeper: 1)]), after: [keeper, sibling])
        #expect(found.contains { $0.invariant == .d4 && $0.detail.contains("shown for its instance") })
    }

    /// Residual, pinned (second review of pklnx/dokumentum-legacy#355, N2; for #38): copies from before pklnx/dokumentum-legacy#339 can be read one millisecond apart
    /// by two devices. K (instance 1) is shown and holds tag T; A (plain) and B (with T) are instance 2. Device 1 reads B
    /// one millisecond after A, so B is shown; B holds what K holds, and both A and B go. Device 2 reads B at A's
    /// millisecond, so A (the smaller token) is shown and held back (K differs), and B goes. Each plan is safe on its
    /// own view; the union of both removes the whole entry of instance 2, which device 2 showed as A, without T. 4c
    /// narrows the one-view case and does not close this.
    @Test func twoDevicesReadingALegacyDateOneMillisecondApartCanEachDeleteADifferentRow() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1) {
            $0.tags = [uuid(71)]
            $0.modifiedAt = Self.later
        }
        let plain = DedupeFixture.row(2, instance: 2, token: 1)
        let tagged = { (ms: Double) in
            DedupeFixture.row(3, instance: 2, token: 2) {
                $0.tags = [uuid(71)]
                $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(ms)
            }
        }
        let first = DedupePlanner.plan([keeper, plain, tagged(0.001)])
        let second = DedupePlanner.plan([keeper, plain, tagged(0)])
        #expect(first.plan == DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]))
        #expect(second.plan == DedupePlan([.delete(loser: 3, keeper: 1)]))
        let gone = Set((first.plan.operations + second.plan.operations).map(\.loser))
        #expect(gone == [2, 3], "the union removes every row of instance 2")
    }

    /// D4 restates the per-instance rule: a plan that deletes the row shown for its instance while another row of it, or
    /// its keeper when it was the only row, differs is reported, in each of the three cases.
    @Test func theInvariantsReportTheRowShownForItsInstanceDeleted() {
        func report(_ rows: [Row], _ plan: [DedupeOperation<Int>], gone: [Int]) -> [DedupeInvariantViolation] {
            DedupeInvariants.violations(
                before: rows, plan: DedupePlan(plan), after: rows.filter { !gone.contains($0.key) })
        }
        let only = [
            DedupeFixture.row(1, instance: 1, token: 1) {
                $0.tags = [uuid(71)]
                $0.modifiedAt = Self.later
            }, DedupeFixture.row(2, instance: 2, token: 1),
        ]
        var found = report(only, [.delete(loser: 2, keeper: 1)], gone: [2])
        #expect(found.contains { $0.invariant == .d4 && $0.detail.contains("shown for its instance") }, "(a)")
        let across = [
            DedupeFixture.row(1, instance: 1, token: 1),
            DedupeFixture.row(2, instance: 2, token: 1) { $0.tags = [uuid(71)] },
            DedupeFixture.row(3, instance: 2, token: 2) { $0.modifiedAt = Self.later },
        ]
        found = report(across, [.delete(loser: 3, keeper: 1)], gone: [3])
        #expect(found.contains { $0.invariant == .d4 && $0.detail.contains("shown for its instance") }, "(c)")
        let three = [
            DedupeFixture.row(1, token: 1), DedupeFixture.row(2, token: 2) { $0.tags = [uuid(71)] },
            DedupeFixture.row(3, token: 3) { $0.modifiedAt = Self.later },
        ]
        found = report(three, [.delete(loser: 3, keeper: 1)], gone: [3])
        #expect(found.contains { $0.invariant == .d4 && $0.detail.contains("shown for its instance") }, "(b)")
        // Nothing differs, or the deleted row is not the one shown: no such report.
        let equal = [DedupeFixture.row(1, instance: 1, token: 1), DedupeFixture.row(2, instance: 2, token: 1)]
        #expect(report(equal, [.delete(loser: 2, keeper: 1)], gone: [2]).isEmpty)
        let notShown = [
            DedupeFixture.row(1, token: 1), DedupeFixture.row(2, token: 2) { $0.tags = [uuid(71)] },
            DedupeFixture.row(3, token: 3) { $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(-60) },
        ]
        #expect(
            !report(notShown, [.delete(loser: 3, keeper: 1)], gone: [3]).contains {
                $0.detail.contains("shown for its instance")
            })
    }

    /// Every field of the shown-copy list, alone: L shown, L deleted, K differs in that field only; D4 names the field,
    /// for the pair rule and for the per-instance rule. Dropping a field from the list fails the test for that field.
    @Test func theInvariantsNameEachFieldOfTheShownCopyList() {
        let day = DedupeFixture.epoch.addingTimeInterval(86_400)
        let fields: [(String, (inout Row) -> Void)] = [
            ("tags", { $0.tags = [uuid(71)] }), ("title", { $0.title = "Other" }),
            ("documentDate", { $0.documentDate = day }), ("isInbox", { $0.isInbox = false }),
            ("correspondent", { $0.correspondent = uuid(81) }), ("documentType", { $0.documentType = uuid(82) }),
            ("notes", { $0.notes = "x" }), ("isFavorite", { $0.isFavorite = true }),
            ("deadlineDay", { $0.deadlineDay = "2026-12-01" }), ("deadlineLabel", { $0.deadlineLabel = "Pay" }),
            ("deadlineSetAt", { $0.deadlineSetAt = day }), ("deadlineDoneAt", { $0.deadlineDoneAt = day }),
            ("deadlineDismissedDay", { $0.deadlineDismissedDay = "2026-01-01" }),
            ("archiveSerialNumber", { $0.archiveSerialNumber = 7 }),
        ]
        let plan = DedupePlan<Int>([.delete(loser: 2, keeper: 1)])
        for (name, field) in fields {
            // The same instance, L modified later: shown over K (the pair rule), and the row shown for its instance.
            let pair = DedupeFixture.pair(keeper: field, loser: { $0.modifiedAt = Self.later })
            let pairFound = DedupeInvariants.violations(before: pair, plan: plan, after: [pair[0]])
            #expect(
                pairFound.contains {
                    $0.invariant == .d4 && $0.detail.contains("copy shown over") && $0.detail.hasSuffix("in \(name)")
                },
                "\(name): pair rule")
            #expect(
                pairFound.contains {
                    $0.invariant == .d4 && $0.detail.contains("shown for its instance")
                        && $0.detail.hasSuffix("in \(name)")
                },
                "\(name): per-instance rule, a sibling")
            // L the only row of instance 2, K of instance 1 modified later: only the per-instance rule can fire.
            let only = [
                DedupeFixture.row(1, instance: 1, token: 1) {
                    field(&$0)
                    $0.modifiedAt = Self.later
                }, DedupeFixture.row(2, instance: 2, token: 1),
            ]
            let onlyFound = DedupeInvariants.violations(before: only, plan: plan, after: [only[0]])
            #expect(
                onlyFound.contains {
                    $0.invariant == .d4 && $0.detail.contains("shown for its instance")
                        && $0.detail.hasSuffix("in \(name)")
                },
                "\(name): per-instance rule, the keeper")
        }
    }

    // MARK: what a reader may show, against the whole plan (second review of pklnx/dokumentum-legacy#355, B1)

    /// K and K2 are instance 1. K2 holds tag T and was modified later, so a reader shows K2 for instance 1, not K.
    static let hiddenKeeper = DedupeFixture.row(1, instance: 1, token: 1)
    static let taggedSibling = DedupeFixture.row(2, instance: 1, token: 2) {
        $0.tags = [uuid(71)]
        $0.modifiedAt = Self.later
    }

    /// The second reviewer's probe (f): K and K2 as above; L is the only row of instance 2, plain and equal to K. An
    /// earlier plan of #32 deleted L: it compared L with K, but after the delete a reader shows K2 for the document, and T
    /// is back. L stays now, whatever its date and in every input order (K2, holding a tag K lacks, is lossy). D4
    /// reports the old plan. Where K is shown for instance 1 (modified after K2), the entry that stays shows what L
    /// showed: L goes, and D4 is quiet.
    @Test func theOnlyRowOfAnInstanceStaysWhereItsKeepersInstanceShowsAnotherRow() {
        for offset in [-30.0, 0, 30, 90] {
            let loser = DedupeFixture.row(3, instance: 2, token: 1) {
                $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(offset)
            }
            for order in DedupeFixture.permutations([Self.hiddenKeeper, Self.taggedSibling, loser]) {
                let outcome = DedupePlanner.plan(order)
                #expect(outcome.plan.isEmpty, "L modified at \(offset) s")
                #expect(outcome.deferrals == [.lossy: [Self.group], .conflict: [Self.group]], "L at \(offset) s")
            }
        }
        let loser = DedupeFixture.row(3, instance: 2, token: 1)
        let rows = [Self.hiddenKeeper, Self.taggedSibling, loser]
        let old = DedupeInvariants.violations(
            before: rows, plan: DedupePlan([.delete(loser: 3, keeper: 1)]),
            after: [Self.hiddenKeeper, Self.taggedSibling])
        #expect(
            old.contains {
                $0.invariant == .d4 && $0.detail.contains("entry of 3 is gone") && $0.detail.hasSuffix("in tags")
            })
        var shownKeeper = Self.hiddenKeeper
        shownKeeper.modifiedAt = Self.later.addingTimeInterval(60)
        let shown = [shownKeeper, Self.taggedSibling, loser]
        for order in DedupeFixture.permutations(shown) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan == DedupePlan([.delete(loser: 3, keeper: 1)]), "K shown: L goes")
            #expect(outcome.deferrals == [.lossy: [Self.group]])
        }
        #expect(
            DedupeInvariants.violations(
                before: shown, plan: DedupePlan([.delete(loser: 3, keeper: 1)]),
                after: [shownKeeper, Self.taggedSibling]
            ).isEmpty)
    }

    /// (f2): the same with two equal plain rows of instance 2, S (token 1, the one shown at equal dates) and L (token
    /// 2). Each delete alone leaves a row of instance 2, and both together leave none, so the plan is judged as a
    /// whole: S stays (a conflict) and L goes, and instance 2 keeps its entry. D4 reports an earlier plan of #32, which
    /// deleted both. Where K is shown for instance 1, both go.
    @Test func twoDeletesThatTogetherRemoveAnEntryAreJudgedTogether() {
        let shownRow = DedupeFixture.row(3, instance: 2, token: 1)
        let loser = DedupeFixture.row(4, instance: 2, token: 2)
        let rows = [Self.hiddenKeeper, Self.taggedSibling, shownRow, loser]
        for order in DedupeFixture.permutations(rows) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan == DedupePlan([.delete(loser: 4, keeper: 1)]), "S stays, L goes")
            #expect(outcome.deferrals == [.lossy: [Self.group], .conflict: [Self.group]])
        }
        let both = DedupePlan<Int>([.delete(loser: 3, keeper: 1), .delete(loser: 4, keeper: 1)])
        let old = DedupeInvariants.violations(
            before: rows, plan: both, after: [Self.hiddenKeeper, Self.taggedSibling])
        #expect(
            old.contains {
                $0.invariant == .d4 && $0.detail.contains("entry of 3 is gone") && $0.detail.hasSuffix("in tags")
            })
        var shownKeeper = Self.hiddenKeeper
        shownKeeper.modifiedAt = Self.later.addingTimeInterval(60)
        let shown = [shownKeeper, Self.taggedSibling, shownRow, loser]
        for order in DedupeFixture.permutations(shown) {
            #expect(DedupePlanner.plan(order).plan == both, "K shown: both go")
        }
        #expect(
            DedupeInvariants.violations(before: shown, plan: both, after: [shownKeeper, Self.taggedSibling]).isEmpty)
    }

    /// D4 judges what a reader may show for an `instanceID` that keeps rows, too: K is instance 1, S (token 1, plain)
    /// is shown for instance 2, and X (token 2) holds tag T. A plan that deletes S makes a reader show X, which no row
    /// shown before held. The same plan with X plain is quiet.
    @Test func theInvariantsReportAnInstanceThatShowsOtherDataAfterThePlan() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1)
        let shownRow = DedupeFixture.row(2, instance: 2, token: 1)
        let tagged = DedupeFixture.row(3, instance: 2, token: 2) { $0.tags = [uuid(71)] }
        let plan = DedupePlan<Int>([.delete(loser: 2, keeper: 1)])
        let found = DedupeInvariants.violations(
            before: [keeper, shownRow, tagged], plan: plan, after: [keeper, tagged])
        #expect(found.contains { $0.invariant == .d4 && $0.detail.contains("a reader may show 3, unlike every row") })
        let plain = DedupeFixture.row(3, instance: 2, token: 2)
        #expect(
            DedupeInvariants.violations(before: [keeper, shownRow, plain], plan: plan, after: [keeper, plain]).isEmpty)
    }

    // MARK: the reviews of pklnx/dokumentum-legacy#355: I7, two devices, and the residual of a row not yet received

    /// The first review's I7 case of pklnx/dokumentum-legacy#355: K is instance 1, holds tag T and was edited last; L is instance 2, holds
    /// T and is the row shown for it; X is instance 2 and plain. One plan deletes X and L, and a second plan has nothing
    /// to do, in every input order. Before, L was held back by X, which the same plan deleted, so L went only in a
    /// second run. Where X holds a tag K lacks, X stays (lossy), and L stays with it.
    @Test func oneRunLeavesNothingToDoWhereAShownRowsSiblingGoesWithIt() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1) {
            $0.tags = [uuid(71)]
            $0.modifiedAt = Self.later
        }
        let shownRow = DedupeFixture.row(2, instance: 2, token: 1) {
            $0.tags = [uuid(71)]
            $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(30)
        }
        let plain = DedupeFixture.row(3, instance: 2, token: 2)
        for order in DedupeFixture.permutations([keeper, shownRow, plain]) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan == DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]))
            let after = outcome.plan.apply(to: order).rows
            #expect(DedupePlanner.plan(after).plan.isEmpty, "a second plan has nothing to do")
            #expect(DedupeInvariants.violations(before: order, plan: outcome.plan, after: after).isEmpty)
        }
        let tagged = DedupeFixture.row(3, instance: 2, token: 2) { $0.tags = [uuid(72)] }
        #expect(DedupePlanner.plan([keeper, shownRow, tagged]).plan.isEmpty)
    }

    /// The re-check: K is instance 1, holds notes and was edited later; L (notes) and D (plain) are instance 2, without
    /// tokens and at one date, so they tie and each may be shown. Round 1 judges each with the other gone: L holds what
    /// K holds and passes, D differs from K and is deferred. Round 2 judges L again with D staying, and D differs from L:
    /// L is deferred too. Without the re-check, L would go while D, which differs, stays.
    @Test func aRowDeferredInOneRoundHoldsBackItsShownSiblingInTheNext() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1) {
            $0.notes = "mine"
            $0.modifiedAt = Self.later
        }
        let noted = DedupeFixture.row(2, instance: 2, token: nil) { $0.notes = "mine" }
        let plain = DedupeFixture.row(3, instance: 2, token: nil)
        for order in DedupeFixture.permutations([keeper, noted, plain]) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan.isEmpty, "both rows of instance 2 stay")
            #expect(outcome.deferrals == [.conflict: [Self.group]])
        }
    }

    /// The second review's split of pklnx/dokumentum-legacy#355: K and K2 are instance 1, and K2 holds tag T and was edited later, so a
    /// reader shows K2 for it; L and S are instance 2, plain and equal to K, and L (the smaller token) is shown.
    static let splitRows = [
        DedupeFixture.row(1, instance: 1, token: 1), DedupeShownCopyTests.taggedSibling,
        DedupeFixture.row(3, instance: 2, token: 1), DedupeFixture.row(4, instance: 2, token: 2),
    ]

    /// Both devices' plans for the split: the first with S lagging as `lag` says, the second with the true rows. Each
    /// plan must leave L, only the second deletes S, and the union of both deletes, applied to the true rows, changes
    /// nothing a reader may show. Before, the lagging device deleted L (S stayed and equals it), the other deleted S,
    /// and together they removed instance 2, so the document showed T again. D4 reports that old plan on the lagging
    /// view: L was shown and differs from K2.
    static func expectNoSplit(_ lag: (inout Row) -> Void, sourceLocation: SourceLocation = #_sourceLocation) {
        var lagging = Self.splitRows
        lag(&lagging[3])
        let first = DedupePlanner.plan(lagging).plan
        let second = DedupePlanner.plan(Self.splitRows).plan
        #expect(first.isEmpty, "the lagging device keeps L", sourceLocation: sourceLocation)
        #expect(second == DedupePlan([.delete(loser: 4, keeper: 1)]), sourceLocation: sourceLocation)
        let operations = first.operations + second.operations
        #expect(
            DedupePropertyTests.readerViewChange(Self.splitRows, operations) == nil, sourceLocation: sourceLocation)
        let old = DedupeInvariants.violations(
            before: lagging, plan: DedupePlan([.delete(loser: 3, keeper: 1)]), after: lagging.filter { $0.key != 3 })
        #expect(
            old.contains {
                $0.invariant == .d4 && $0.detail.contains("shown for its instance and differs from 2 in tags")
            }, sourceLocation: sourceLocation)
    }

    /// The split with S still downloading its file on one device.
    @Test func aDownloadOnOneDeviceDoesNotSplitTheTwoPlans() {
        Self.expectNoSplit { $0.linkedBlobs.remove(.file) }
    }

    /// The split with S still being processed on one device.
    @Test func aProcessingRunOnOneDeviceDoesNotSplitTheTwoPlans() {
        Self.expectNoSplit { $0.processingStateRaw = "processing" }
    }

    /// Residual, pinned (for #38; the maintainer's decision on fix round 5): a row one device has not received yet.
    /// K is instance 1 and plain; L (token 1, shown) and X (token 2, with tag T) are instance 2. A device that has X
    /// keeps L: X stays (K lacks T) and differs from L. A device without X sees L as the only row of instance 2, equal
    /// to K, and deletes it; once X arrives, a reader shows X for instance 2, with T. No rule that reads only the view
    /// can see X; the settle of part 3 bounds it, as it bounds an edit not yet received.
    @Test func aRowThatHasNotArrivedIsTheResidual() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1)
        let shownRow = DedupeFixture.row(2, instance: 2, token: 1)
        let unseen = DedupeFixture.row(3, instance: 2, token: 2) { $0.tags = [uuid(71)] }
        #expect(DedupePlanner.plan([keeper, shownRow, unseen]).plan.isEmpty)
        let without = DedupePlanner.plan([keeper, shownRow]).plan
        #expect(without == DedupePlan([.delete(loser: 2, keeper: 1)]))
        #expect(DedupePropertyTests.readerViewChange([keeper, shownRow, unseen], without.operations) != nil)
    }

    // MARK: what a reader shows also holds the trash state, the trash date and the bytes (an additional review)

    static let trashedAt = DedupeFixture.epoch.addingTimeInterval(86_400)

    /// Expects `rows` to delete nothing, in every input order, with the deferrals `deferrals`; and D4 to report the
    /// plan `old` (what an earlier plan of #32 planned) with a D4 detail that ends in `field`.
    static func expectKept(
        _ rows: [Row], _ deferrals: [DedupeDeferral: Set<UUID>], old: [DedupeOperation<Int>], field: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for order in DedupeFixture.permutations(rows) {
            let outcome = DedupePlanner.plan(order)
            #expect(outcome.plan.isEmpty, sourceLocation: sourceLocation)
            #expect(outcome.deferrals == deferrals, sourceLocation: sourceLocation)
        }
        let gone = Set(old.map(\.loser))
        let found = DedupeInvariants.violations(
            before: rows, plan: DedupePlan(old), after: rows.filter { !gone.contains($0.key) })
        #expect(
            found.contains { $0.invariant == .d4 && $0.detail.hasSuffix("in \(field)") }, "D4 names \(field)",
            sourceLocation: sourceLocation)
    }

    /// Case 6: K (instance 1, token 1) is live; K2 (instance 1, token 2) is trashed and edited later, so a reader shows
    /// K2 for instance 1: the document is in the Trash there. L (instance 2) is live. Deleting L (it equals K) would
    /// move the document into the Trash. L stays. Where K is shown for instance 1, L goes.
    @Test func aLiveEntryStaysWhereTheKeepersInstanceShowsATrashedRow() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1)
        let trashed = DedupeFixture.row(2, instance: 1, token: 2) {
            $0.deletedAt = Self.trashedAt
            $0.modifiedAt = Self.later
        }
        let loser = DedupeFixture.row(3, instance: 2, token: 1) {
            $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(30)
        }
        Self.expectKept(
            [keeper, trashed, loser], [.trash: [Self.group], .conflict: [Self.group]],
            old: [.delete(loser: 3, keeper: 1)], field: "trash state")
        var shownKeeper = keeper
        shownKeeper.modifiedAt = Self.later.addingTimeInterval(30)
        #expect(DedupePlanner.plan([shownKeeper, trashed, loser]).plan == DedupePlan([.delete(loser: 3, keeper: 1)]))
    }

    /// Case 1: K (instance 1) and T (instance 2, shown) are trashed at one date; S (instance 2, older) is live. Deleting
    /// T would bring the document back into the library as S. T stays. Where S is trashed too, both go.
    @Test func aTrashedEntryStaysWhereASiblingThatStaysIsLive() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1) {
            $0.deletedAt = Self.trashedAt
            $0.modifiedAt = Self.later
        }
        let shownRow = DedupeFixture.row(2, instance: 2, token: 1) {
            $0.deletedAt = Self.trashedAt
            $0.modifiedAt = Self.later
        }
        let live = DedupeFixture.row(3, instance: 2, token: 2)
        Self.expectKept(
            [keeper, shownRow, live], [.trash: [Self.group], .conflict: [Self.group]],
            old: [.delete(loser: 2, keeper: 1)], field: "trash state")
        var trashedToo = live
        trashedToo.deletedAt = Self.trashedAt
        #expect(
            DedupePlanner.plan([keeper, shownRow, trashedToo]).plan
                == DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]))
    }

    /// Case 2: K (instance 1) and L (instance 2, shown) are live; S (instance 2, older) is trashed. Deleting L would
    /// move instance 2 into the Trash. L stays. Where S is live, both go.
    @Test func aLiveEntryStaysWhereASiblingThatStaysIsTrashed() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1)
        let shownRow = DedupeFixture.row(2, instance: 2, token: 1) {
            $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(30)
        }
        let trashed = DedupeFixture.row(3, instance: 2, token: 2) { $0.deletedAt = Self.trashedAt }
        Self.expectKept(
            [keeper, shownRow, trashed], [.trash: [Self.group], .conflict: [Self.group]],
            old: [.delete(loser: 2, keeper: 1)], field: "trash state")
        var live = trashed
        live.deletedAt = nil
        #expect(
            DedupePlanner.plan([keeper, shownRow, live]).plan
                == DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]))
    }

    /// The hash case: L (instance 2, shown) equals K; S (instance 2) has other bytes, so it stays (inconsistent).
    /// Deleting L would make the entry show other bytes. L stays. Where S has L's bytes, both go.
    @Test func aShownRowStaysWhereASiblingThatStaysHasOtherBytes() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1)
        let shownRow = DedupeFixture.row(2, instance: 2, token: 1) {
            $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(30)
        }
        let other = DedupeFixture.row(3, instance: 2, token: 2) { $0.contentHash = "other" }
        Self.expectKept(
            [keeper, shownRow, other], [.inconsistent: [Self.group], .conflict: [Self.group]],
            old: [.delete(loser: 2, keeper: 1)], field: "contentHash")
        #expect(
            DedupePlanner.plan([keeper, shownRow, DedupeFixture.row(3, instance: 2, token: 2)]).plan
                == DedupePlan([.delete(loser: 2, keeper: 1), .delete(loser: 3, keeper: 1)]))
    }

    /// The retention case: K (instance 1) and T (instance 2, shown) are trashed at one date; S (instance 2) was trashed
    /// an hour earlier and is being processed, so it stays. Deleting T would leave the entry with S's earlier date, and
    /// the purge would take it an hour sooner. T stays. Where S was trashed an hour later, T goes.
    @Test func aShownTrashedRowStaysWhereASiblingThatStaysWasTrashedEarlier() {
        let keeper = DedupeFixture.row(1, instance: 1, token: 1) { $0.deletedAt = Self.trashedAt }
        let shownRow = DedupeFixture.row(2, instance: 2, token: 1) {
            $0.deletedAt = Self.trashedAt
            $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(30)
        }
        let earlier = DedupeFixture.row(3, instance: 2, token: 2) {
            $0.deletedAt = Self.trashedAt.addingTimeInterval(-3_600)
            $0.processingStateRaw = "processing"
        }
        Self.expectKept(
            [keeper, shownRow, earlier], [.processing: [Self.group], .conflict: [Self.group]],
            old: [.delete(loser: 2, keeper: 1)], field: "deletedAt")
        var later = earlier
        later.deletedAt = Self.trashedAt.addingTimeInterval(3_600)
        #expect(DedupePlanner.plan([keeper, shownRow, later]).plan == DedupePlan([.delete(loser: 2, keeper: 1)]))
    }
}
