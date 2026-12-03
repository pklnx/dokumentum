import Foundation
import Testing

@testable import DokumentumKit

/// The rule for planner changes (`sync-repair.md`, "A rule for every planner change after 3e"; pklnx/dokumentum-legacy#388): a change of the
/// planner is safe if **the union of the old and the new rule's plans on one view changes nothing a reader may show
/// and deletes no keeper**. The new plan need not be a subset of the old one: a deferral before 4c can change which
/// rows a round of 4c counts as gone, and so release a delete the old rule held (pklnx/dokumentum-legacy#388's shape, pinned below). The
/// previous rules are frozen copies in the test target: `DedupeFrozenRule337` (before `originalFileName` and
/// `sourceRaw` were compared) and `DedupeFrozenRule388` (before 4c's trash clause of the keepers' `instanceID`).
/// Each check here states what the argument of the rule proves for every view, so a new draw order cannot make it
/// fail: (1) the union, (2) every pair deferral of a previous rule is one of the live rule, (3) equality where the
/// change cannot apply. Plans are compared whole, because 4c judges the whole plan. The frozen copies freeze the
/// planner's own conditions only: they read the live `CopyOrder.precedes`, `CopyOrder.pick` and `ProcessingState`, so
/// a change to any of them moves both sides of the comparison at once, is a planner change like any other, and needs
/// its own frozen copy that inlines the old code of what changes. The comparison sees only what its generators vary:
/// `randomView` puts a non-default value on every user field the planner compares (the reach check, driven by
/// `DedupeFieldRules`), so a change that compares a field it does not vary must vary it first; and
/// `DedupePropertyTests.trashGapGroup` reaches the trash dates that 4c's trash clause reads.
struct DedupePlannerChangeTests {
    typealias Row = DedupeRow
    typealias Oracle = DedupePropertyTests
    typealias Operations = Set<DedupeOperation<Int>>

    /// One random view: a group from one of part 2's generators (the property test's records, the reader-view oracle's
    /// groups, the split-prone groups), seen by a device that may lag in one row (downloading, processing, not
    /// arrived) and may hold a stale `nil` token, with another file name or source on some rows. On each fourth row
    /// one of the ten user fields the group generators never vary (`isInbox`, the correspondent, the document type,
    /// the five deadline fields, the serial number, `documentDate`) gets a non-default value, so the comparison of
    /// condition 4 meets rows that differ in it; the correspondent, the type and the serial number get one of two
    /// values, so two such rows can disagree too. The reach check below counts them.
    static func randomView(_ index: Int, _ generator: inout SeededGenerator) -> [Row] {
        var rows: [Row]
        switch index % 3 {
        case 0:
            rows = Oracle.records(&generator, equal: Bool.random(using: &generator)).enumerated().map { key, record in
                DedupeFixture.row(key, instance: record.instance, token: record.token) {
                    record.edit(&$0)
                    $0.modifiedAt = record.modified
                }
            }
        case 1: rows = Oracle.oracleGroup(&generator)
        default: rows = Oracle.splitProneGroup(&generator).rows
        }
        let lag = Oracle.Lag.allCases.randomElement(using: &generator)!
        rows = Oracle.view(of: rows, lag, at: Int.random(in: 0..<rows.count, using: &generator))
        for position in rows.indices {
            if Int.random(in: 0..<6, using: &generator) == 0 { rows[position].tiebreaker = nil }
            if Int.random(in: 0..<5, using: &generator) == 0 { rows[position].originalFileName = "Scan 12.pdf" }
            if Int.random(in: 0..<5, using: &generator) == 0 { rows[position].sourceRaw = "scan" }
            // One of the ten user fields the group generators leave at the model default (pklnx/dokumentum-legacy#378), on each fourth row.
            let field = Int.random(in: 0..<10, using: &generator)
            if Int.random(in: 0..<4, using: &generator) == 0 {
                switch field {
                case 0: rows[position].isInbox = false
                case 1: rows[position].correspondent = Bool.random(using: &generator) ? uuid(81) : uuid(83)
                case 2: rows[position].documentType = Bool.random(using: &generator) ? uuid(82) : uuid(84)
                case 3: rows[position].deadlineDay = "2026-01-05"
                case 4: rows[position].deadlineLabel = "Steuer"
                case 5: rows[position].deadlineSetAt = DedupeFixture.epoch.addingTimeInterval(3_600)
                case 6: rows[position].deadlineDoneAt = DedupeFixture.epoch.addingTimeInterval(7_200)
                case 7: rows[position].deadlineDismissedDay = "2026-01-06"
                case 8: rows[position].archiveSerialNumber = Int.random(in: 1...2, using: &generator)
                default: rows[position].documentDate = DedupeFixture.epoch.addingTimeInterval(3_600)
                }
            }
        }
        return rows
    }

    /// A non-default value for each user field condition 4 compares, by the snapshot property that carries it, with
    /// the least number of rows (over the 60,000 views) that must hold one. The list is driven by
    /// `DedupeFieldRules.documentRow` (rule `equalOrDefault`, and `title` and `documentDate`, which must be equal),
    /// the pattern of `DedupeFingerprintTests.changes`: a field added to the rules with one of those rules fails the
    /// set check below until it has an entry here, and the count check until `randomView` varies it. Every row of the
    /// generators carries the fixture's title and `documentDate`, so a row that differs from them is non-default;
    /// `title`, `notes` and `isFavorite` are varied by the group generators (`Oracle.records`, `Oracle.oracleGroup`),
    /// which is why `title`'s minimum is lower.
    static let reach: [String: (minimum: Int, nonDefault: @Sendable (Row) -> Bool)] = [
        "title": (1_000, { $0.title != "Rechnung" }),
        "documentDate": (5_000, { $0.documentDate != DedupeFixture.epoch }),
        "isInbox": (5_000, { !$0.isInbox }),
        "correspondent": (5_000, { $0.correspondent != nil }),
        "documentType": (5_000, { $0.documentType != nil }),
        "notes": (5_000, { !$0.notes.isEmpty }),
        "isFavorite": (5_000, { $0.isFavorite }),
        "archiveSerialNumber": (5_000, { $0.archiveSerialNumber != 0 }),
        "deadlineDay": (5_000, { !$0.deadlineDay.isEmpty }),
        "deadlineLabel": (5_000, { !$0.deadlineLabel.isEmpty }),
        "deadlineSetAt": (5_000, { $0.deadlineSetAt != nil }),
        "deadlineDoneAt": (5_000, { $0.deadlineDoneAt != nil }),
        "deadlineDismissedDay": (5_000, { !$0.deadlineDismissedDay.isEmpty }),
    ]

    /// A previous rule: its name and its plan.
    struct PreviousRule: Sendable, CustomTestStringConvertible {
        var name: String
        var plan: @Sendable ([Row]) -> Operations
        var firstFailure: @Sendable (Row, Row) -> Bool

        var testDescription: String { name }

        static let all = [
            PreviousRule(
                name: "#38", plan: { Set(DedupeFrozenRule337.plan($0).operations) },
                firstFailure: { DedupeFrozenRule337.firstFailure(loser: $0, keeper: $1) }),
            PreviousRule(
                name: "pklnx/dokumentum-legacy#388", plan: { Set(DedupeFrozenRule388.plan($0).operations) },
                firstFailure: { DedupeFrozenRule388.firstFailure(loser: $0, keeper: $1) }),
        ]
    }

    static func live(_ rows: [Row]) -> Operations { Set(DedupePlanner.plan(rows).plan.operations) }

    /// The union of plans as one operation list: one operation per loser. Every rule names the first of the tied
    /// keepers in the date-free total order, so two plans that delete one row name the same keeper.
    static func union(_ plans: Operations...) -> [DedupeOperation<Int>] {
        var seen: Set<Int> = []
        return plans.flatMap { $0 }.sorted { $0.loser < $1.loser }.filter { seen.insert($0.loser).inserted }
    }

    /// Where a view of `forEachView` comes from.
    enum Source: String {
        case random = "view"
        case gap = "gap view"
        case siblingGap = "sibling gap view"
        case deadlineGap = "deadline gap view"
    }

    /// The views of the checks: 60,000 of `randomView` (seed 362); 20,000 of `trashGapGroup` (seed 3881), which reach
    /// the trash dates 4c's trash clause reads; 20,000 of them with a sibling in instance 2 (seed 3883), which reach
    /// that clause where a sibling of L stays (the first review of pklnx/dokumentum-legacy#401, B1); and 20,000 with a `deadlineDoneAt` on
    /// some rows of instance 1 (seed 3882), which reach views where the live plan is not a subset of the #38
    /// rule's (the second review of pklnx/dokumentum-legacy#401, N3). `body` gets the index, the view and its source.
    static func forEachView(_ body: (Int, [Row], Source) -> Void) {
        var generator = SeededGenerator(seed: 362)
        for index in 0..<60_000 { body(index, Self.randomView(index, &generator), .random) }
        var gap = SeededGenerator(seed: 3_881)
        for index in 0..<20_000 { body(index, Oracle.trashGapGroup(&gap).rows, .gap) }
        var siblingGap = SeededGenerator(seed: 3_883)
        for index in 0..<20_000 { body(index, Oracle.trashGapGroup(&siblingGap, sibling: true).rows, .siblingGap) }
        var deadlineGap = SeededGenerator(seed: 3_882)
        for index in 0..<20_000 { body(index, Oracle.trashGapGroup(&deadlineGap, deadlines: true).rows, .deadlineGap) }
    }

    /// The minimal rows of a view of one group: no row of it precedes them.
    static func minimal(_ view: [Row]) -> [Row] {
        view.filter { row in !view.contains { CopyOrder.precedes($0.orderCopy, row.orderCopy) } }
    }

    // MARK: (1) The union

    /// **The union is safe** against each previous rule, over the views of `forEachView`: the union of the live plan
    /// and the previous rule's plan deletes no minimal row, every keeper it names stays, and it changes nothing a
    /// reader may show (`readerViewChange`: the user data, the tags, the bytes, the trash state, and a trash date not
    /// earlier). The trash date of a vanished entry holds by the argument only where both rules hold 4c's trash clause
    /// of the keepers' `instanceID`. Neither previous rule does, so it is checked only where the live plan deleted the
    /// vanished shown row; where only the previous rule did, it is the residual of a rule that never deleted on a
    /// CloudKit store (`sync-repair.md`). That limit is a precaution these views do not reach: without it, the check
    /// finds no change either, at these seeds (N3 of the first and N2 of the second review of pklnx/dokumentum-legacy#401). The test has
    /// power: the previous rule adds a delete to the live plan in enough views, and the deadline gap views hold views
    /// where the live plan is not a subset of the #38 rule's (1,463 at seed 3882; pklnx/dokumentum-legacy#388's shape below is one). At
    /// these seeds no view has a live plan outside the pklnx/dokumentum-legacy#388 rule's. Counter-proof of B1 of the first review of pklnx/dokumentum-legacy#401:
    /// with 4c's trash clause only where no row of L's `instanceID` stays, the union with the #38 rule changes what
    /// a reader shows in 33 sibling gap views.
    @Test(arguments: PreviousRule.all) func theUnionWithThePreviousRuleChangesNothingAReaderMayShow(
        _ previous: PreviousRule
    ) {
        var (changing, keeperLost, unionAdds, notSubset) = (0, 0, 0, 0)
        var first: String?
        Self.forEachView { index, view, source in
            let (new, old) = (Self.live(view), previous.plan(view))
            let union = Self.union(new, old)
            let losers = Set(union.map(\.loser))
            if Set(union) != new { unionAdds += 1 }
            if !new.isSubset(of: old) { notSubset += 1 }
            let place = "\(source.rawValue) \(index)"
            if Self.minimal(view).contains(where: { losers.contains($0.key) })
                || union.contains(where: { losers.contains($0.keeper) })
            {
                keeperLost += 1
                if first == nil { first = "\(place): a keeper goes, new \(new), old \(old)" }
            }
            let checked = Set(new.map(\.loser))
            if let change = Oracle.readerViewChange(view, union, vanishedDatesOf: checked) {
                changing += 1
                if first == nil { first = "\(place): \(change), new \(new), old \(old)" }
            }
        }
        #expect(changing == 0, "\(previous.name): \(changing) views, first: \(first ?? "-")")
        #expect(keeperLost == 0, "\(previous.name): \(keeperLost) views, first: \(first ?? "-")")
        #expect(unionAdds > 500, "\(previous.name): the previous rule adds a delete in \(unionAdds) views")
        #expect(
            previous.name != "#38" || notSubset > 500,
            "\(previous.name): the live plan is not a subset of the previous one in \(notSubset) views")
    }

    // MARK: (2) Pair conditions are only added

    /// **Every pair deferral of a previous rule is one of the live rule**, row by row: for every row that is not minimal
    /// and every minimal row before it, if a condition but 4c of the previous rule fails, a condition of the live rule
    /// fails too. Condition (2) of the rule keeps each plan's own D4 against its keepers. It holds by construction and
    /// reads the live conditions (`DedupeConditions`, internal), so a change that drops one is caught here and not
    /// only by the invariants.
    @Test(arguments: PreviousRule.all) func everyPairDeferralOfThePreviousRuleStays(_ previous: PreviousRule) {
        var (pairs, deferred, dropped) = (0, 0, 0)
        var first: String?
        Self.forEachView { index, view, source in
            let minimal = Self.minimal(view)
            for loser in view where !minimal.contains(where: { $0.key == loser.key }) {
                for keeper in minimal where CopyOrder.precedes(keeper.orderCopy, loser.orderCopy) {
                    pairs += 1
                    guard previous.firstFailure(loser, keeper) else { continue }
                    deferred += 1
                    if DedupeConditions.firstFailure(loser: loser, keeper: keeper) == nil {
                        dropped += 1
                        if first == nil {
                            first = "\(source.rawValue) \(index): \(loser.key) against \(keeper.key)"
                        }
                    }
                }
            }
        }
        #expect(dropped == 0, "\(previous.name): \(dropped) pairs, first: \(first ?? "-")")
        #expect(deferred > 10_000, "\(previous.name): the previous rule defers \(deferred) of \(pairs) pairs")
    }

    // MARK: (3) Equality where the change cannot apply

    /// **The plans are equal where the change cannot apply**, over the views of `forEachView`. 4c's trash clause of the
    /// keepers' `instanceID` cannot fail where no trashed row of a minimal row's `instanceID` was trashed earlier than
    /// a trashed row that is not minimal (the clause compares a loser, which is never minimal, with the rows of its
    /// keepers' `instanceID`; the second review of pklnx/dokumentum-legacy#401, N4): there the live plan equals the pklnx/dokumentum-legacy#388 rule's. That
    /// holds in every view with one trash date and in some with two. Where, in addition, every row holds one file name
    /// and one source, it equals the #38 rule's (which also checks both frozen copies against the planner). Every
    /// user field the comparison reads is non-default on enough rows, or the comparison sees only defaults and a
    /// change that compares a field differently bites nothing. The live rule defers more somewhere, or the test proves
    /// nothing: the previous rules delete in enough views, the live plan differs from each in enough of the others,
    /// and enough views with two trash dates are compared.
    @Test func theLivePlanEqualsThePreviousRulesWhereTheChangeCannotApply() {
        let compared = Set(
            DedupeFieldRules.documentRow
                .filter { $0.value.rule == .equalOrDefault || $0.key == "title" || $0.key == "documentDate" }
                .values.flatMap(\.snapshot))
        #expect(Set(Self.reach.keys) == compared, "a compared field has no reach entry here, or an entry names none")
        var (notEqual, deleting, oneImportDeleting, otherImport, otherDates, twoDates) = (0, 0, 0, 0, 0, 0)
        var varied: [String: Int] = [:]
        var first: String?
        Self.forEachView { index, view, source in
            if source == .random {
                for row in view {
                    for (property, entry) in Self.reach where entry.nonDefault(row) {
                        varied[property, default: 0] += 1
                    }
                }
            }
            let new = Self.live(view)
            let (before, earlier) = (Self.PreviousRule.all[1].plan(view), Self.PreviousRule.all[0].plan(view))
            let place = "\(source.rawValue) \(index)"
            let minimal = Self.minimal(view)
            let keepersInstances = Set(minimal.map(\.instanceID))
            let losers = view.filter { row in !minimal.contains { $0.key == row.key } }
            let keepersRows = view.filter { keepersInstances.contains($0.instanceID) }
            let clauseMayFail = keepersRows.compactMap(\.deletedAt).contains { keeperDate in
                losers.compactMap(\.deletedAt).contains { keeperDate < $0 }
            }
            guard !clauseMayFail else {
                if new != before { otherDates += 1 }
                return
            }
            if Set(view.compactMap(\.deletedAt)).count > 1 { twoDates += 1 }
            if !before.isEmpty { deleting += 1 }
            if new != before {
                notEqual += 1
                if first == nil {
                    first = "\(place): the trash clause cannot fail, new \(new), pklnx/dokumentum-legacy#388 \(before)"
                }
            }
            guard Set(view.map(\.originalFileName)).count == 1 && Set(view.map(\.sourceRaw)).count == 1 else {
                if new != earlier { otherImport += 1 }
                return
            }
            if !earlier.isEmpty { oneImportDeleting += 1 }
            if new != earlier {
                notEqual += 1
                if first == nil {
                    first = "\(place): the trash clause cannot fail, one import, new \(new), #38 \(earlier)"
                }
            }
        }
        #expect(notEqual == 0, "\(notEqual) views differ, first: \(first ?? "-")")
        #expect(
            deleting > 5_000,
            "the pklnx/dokumentum-legacy#388 rule deletes in \(deleting) views where the clause cannot fail")
        #expect(twoDates > 1_000, "\(twoDates) views of two trash dates are compared")
        #expect(oneImportDeleting > 1_000, "the #38 rule deletes in \(oneImportDeleting) views of one import")
        #expect(otherImport > 1_000, "the live rule differs from #38 in \(otherImport) views of two imports")
        #expect(
            otherDates > 100,
            "the live rule differs from pklnx/dokumentum-legacy#388 in \(otherDates) views where the clause can fail")
        for property in Self.reach.keys.sorted() {
            #expect(
                varied[property, default: 0] > Self.reach[property]!.minimum,
                "varies \(property) in \(varied[property, default: 0]) rows")
        }
    }

    // MARK: Pinned shapes

    static func at(_ seconds: Double) -> Date { DedupeFixture.epoch.addingTimeInterval(seconds) }

    /// pklnx/dokumentum-legacy#388's shape: K (token 1), D (token 2, `deadlineDoneAt`) and S (token 3, another source, edited last) are
    /// instance 1; L is instance 2 and equals K. The #38 rule judged S by every pair condition, so its first round of
    /// 4c counted S as gone: D was then the row shown for instance 1, and L failed against D. S failed in the same
    /// round (D stays and differs), both were deferred, and S stayed: nothing went. The live rule defers S at condition
    /// 1, before 4c, so S counts as staying, is the row shown for instance 1 and shows what L shows: L goes. **The new
    /// plan is not a subset of the old one**, and the union, the new plan, changes nothing a reader may show: S is
    /// shown for instance 1 before and after. Counter-proof: without the source in condition 1, the live plan is empty.
    @Test func a388DeferralBeforeFourCReleasesADeleteAndTheUnionIsSafe() {
        let rows = [
            DedupeFixture.row(0, instance: 1, token: 1),
            DedupeFixture.row(1, instance: 1, token: 2) {
                $0.modifiedAt = Self.at(10)
                $0.deadlineDoneAt = Self.at(7_200)
            },
            DedupeFixture.row(2, instance: 1, token: 3) {
                $0.modifiedAt = Self.at(20)
                $0.sourceRaw = "scan"
            },
            DedupeFixture.row(3, instance: 2, token: 1),
        ]
        let (new, old) = (Self.live(rows), Set(DedupeFrozenRule337.plan(rows).operations))
        #expect(new == [.delete(loser: 3, keeper: 0)])
        #expect(old.isEmpty)
        #expect(!new.isSubset(of: old))
        let union = Self.union(new, old)
        #expect(Oracle.readerViewChange(rows, union) == nil)
        let instanceOne = rows.filter { $0.instanceID == uuid(1) }
        #expect(Oracle.mayShow(instanceOne).map(\.key) == [2])
        #expect(Oracle.mayShow(instanceOne.filter { row in !union.contains { $0.loser == row.key } }).map(\.key) == [2])
        #expect(
            DedupeInvariants.violations(before: rows, plan: DedupePlan(Array(new)), after: Array(rows.prefix(3)))
                .isEmpty)
    }

    /// The trash-date gap (pklnx/dokumentum-legacy#388, plan, section 1): every row is trashed, E an hour before L. Instance 1 holds k (token
    /// 1, the oldest date, L), w′ (being processed, E), w (L) and a (edited last, E); instance 2 holds t (L). With
    /// `sibling`, instance 2 also holds t2 (token 2, L, not shown: t is edited at 10 s), a sibling of t that the plan
    /// which deletes t may leave (B1 of the first review of pklnx/dokumentum-legacy#401). `otherSource` puts w, and t2, on another source.
    static func trashGap(otherSource: Bool, sibling: Bool = false) -> [Row] {
        let (early, late) = (Oracle.trashed.addingTimeInterval(-3_600), Oracle.trashed)
        var rows = [
            DedupeFixture.row(0, instance: 1, token: 1) { $0.deletedAt = late },
            DedupeFixture.row(1, instance: 1, token: 2) {
                $0.modifiedAt = Self.at(10)
                $0.deletedAt = early
                $0.processingStateRaw = "processing"
            },
            DedupeFixture.row(2, instance: 1, token: 3) {
                $0.modifiedAt = Self.at(20)
                $0.deletedAt = late
                if otherSource { $0.sourceRaw = "scan" }
            },
            DedupeFixture.row(3, instance: 1, token: 4) {
                $0.modifiedAt = Self.at(30)
                $0.deletedAt = early
            },
            DedupeFixture.row(4, instance: 2, token: 1) {
                if sibling { $0.modifiedAt = Self.at(10) }
                $0.deletedAt = late
            },
        ]
        if sibling {
            rows.append(
                DedupeFixture.row(5, instance: 2, token: 2) {
                    $0.deletedAt = late
                    if otherSource { $0.sourceRaw = "scan" }
                })
        }
        return rows
    }

    /// One way to reach the gap: the true rows, and two plans of them.
    enum GapCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// w of another source: the #38 rule deletes it, a rule that compares the source defers it.
        case otherSource = "another source, two rules"
        /// w being processed on device A: the same rule on two devices.
        case processing = "a processing lag, one rule"
        /// w still downloading its file on device A.
        case download = "a download lag, one rule"
        /// t2, a sibling of t, stays in the plan that deletes t: w being processed and t2 still downloading its file
        /// on device A (B1 of the first review of pklnx/dokumentum-legacy#401).
        case siblingLag = "a sibling of t stays, two lags, one rule"
        /// The same in one view: w and t2 of another source, which the #38 rule deletes.
        case siblingOtherSource = "a sibling of t stays, another source, two rules"

        var testDescription: String { rawValue }

        var truth: [Row] {
            DedupePlannerChangeTests.trashGap(
                otherSource: self == .otherSource || self == .siblingOtherSource,
                sibling: self == .siblingLag || self == .siblingOtherSource)
        }

        /// The two plans whose union applies to the true rows: with `trashClause`, by the live rule; without it, by
        /// the pklnx/dokumentum-legacy#388 rule. The second plan of another source is the #38 rule's either way.
        func plans(trashClause: Bool) -> (Operations, Operations) {
            let rule: ([Row]) -> Operations = {
                trashClause ? DedupePlannerChangeTests.live($0) : Set(DedupeFrozenRule388.plan($0).operations)
            }
            var lagging = truth
            switch self {
            case .otherSource, .siblingOtherSource:
                return (rule(truth), Set(DedupeFrozenRule337.plan(truth).operations))
            case .processing: lagging[2].processingStateRaw = "processing"
            case .download: lagging[2].linkedBlobs.remove(.file)
            case .siblingLag:
                lagging[2].processingStateRaw = "processing"
                lagging[5].linkedBlobs.remove(.file)
            }
            return (rule(lagging), rule(truth))
        }
    }

    /// Each plan alone changes nothing a reader may show. Without 4c's trash clause of the keepers' `instanceID`, one
    /// plan deletes a and t (a reader then shows w for instance 1) and the other w and a, and t2 in the sibling cases
    /// (it holds t, because w′, trashed earlier, is then shown): the union deletes every row a reader showed for
    /// instance 1 and the entry of instance 2, and instance 1 then shows w′, trashed an hour before t. With the clause,
    /// the plan that would delete t holds it (w′ stays and was trashed earlier), and the union changes nothing. In the
    /// sibling cases t2 stays in the plan that deletes t, so the clause must hold whether or not a sibling of L stays.
    /// Counter-proofs: without the clause in the live planner, all five cases fail with "leaves the Trash sooner";
    /// with the clause only where no row of L's `instanceID` stays (the first review of pklnx/dokumentum-legacy#401, B1), the two sibling
    /// cases do.
    @Test(arguments: GapCase.allCases) func theUnionOfTwoPlansKeepsTheTrashDate(_ gapCase: GapCase) {
        let truth = gapCase.truth
        for trashClause in [true, false] {
            let (one, two) = gapCase.plans(trashClause: trashClause)
            #expect(Oracle.readerViewChange(truth, Array(one)) == nil, "\(trashClause): the first plan alone")
            #expect(Oracle.readerViewChange(truth, Array(two)) == nil, "\(trashClause): the second plan alone")
            let change = Oracle.readerViewChange(truth, Self.union(one, two))
            if trashClause {
                #expect(change == nil)
            } else {
                #expect(change?.contains("leaves the Trash sooner") == true, "without the clause: \(change ?? "none")")
            }
        }
    }
}
