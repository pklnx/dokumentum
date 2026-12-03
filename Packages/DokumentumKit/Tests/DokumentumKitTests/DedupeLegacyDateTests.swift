import DokumentumKit
import Foundation
import Testing

/// Oracle D (#32, part 3a, #38; plan rev 4, 2.2 and 4.1): **a legacy date read one millisecond apart**. A row written
/// before pklnx/dokumentum-legacy#339 (2026-11-21) keeps a full-precision `modifiedAt`; the device that did not write it reads it back through
/// CloudKit, which may round it up to the next millisecond. Both devices hold the same rows and read one date
/// differently, so the settle does not help. The maintainer's decision of 2026-11-22 is option (c): **accept it and
/// document it**, with a reset of the CloudKit Development data before the soak (`release.md`, "M2. Soak test"), which
/// removes the cause without code. Production cannot hold such a row. So these tests do not expect "no change": they pin
/// the measured outcomes as known, and a change of the planner that moves them fails here and must say why.
struct DedupeLegacyDateTests {
    typealias Row = DedupeRow
    typealias Oracle = DedupePropertyTests

    // MARK: The generators

    /// The true rows and two devices' readings of them. A third of the rows are moved one millisecond later, so dates one
    /// millisecond apart occur. `legacyShare` percent of the rows are legacy: on the device that did not write it
    /// (either one, at random), half of them read one millisecond later (CloudKit rounding a full-precision date up).
    /// A whole-millisecond row reads the same on both devices.
    static func legacyViews(_ rows: [Row], _ generator: inout SeededGenerator, legacyShare: Int) -> (
        one: [Row], two: [Row]
    ) {
        var truth = rows
        for index in truth.indices where Int.random(in: 0..<3, using: &generator) == 0 {
            truth[index].modifiedAt = truth[index].modifiedAt.addingTimeInterval(0.001)
        }
        var (one, two) = (truth, truth)
        for index in truth.indices where Int.random(in: 0..<100, using: &generator) < legacyShare {
            guard Bool.random(using: &generator) else { continue }
            let roundedUp = truth[index].modifiedAt.addingTimeInterval(0.001)
            if Bool.random(using: &generator) {
                one[index].modifiedAt = roundedUp
            } else {
                two[index].modifiedAt = roundedUp
            }
        }
        return (one, two)
    }

    struct Measured: CustomStringConvertible {
        var deleting = 0
        var rowsDeleted = 0
        var changing = 0
        var first: String?

        var description: String {
            "deleting \(deleting), rows deleted \(rowsDeleted), changing \(changing), first: \(first ?? "-")"
        }
    }

    /// Part 2's generators (the reader-view oracle's groups and the split-prone ones, half each), each group read by two
    /// devices as `legacyViews` describes. Each device plans its own view; the union of both plans' deletes must not
    /// change what a reader may show on either view (`readerViewChange`).
    static func runLegacyOracle(legacyShare: Int, groups count: Int = 40_000) -> Measured {
        var generator = SeededGenerator(seed: 337)
        var measured = Measured()
        for index in 0..<count {
            let rows = index % 2 == 0 ? Oracle.oracleGroup(&generator) : Oracle.splitProneGroup(&generator).rows
            let (one, two) = Self.legacyViews(rows, &generator, legacyShare: legacyShare)
            let operations = DedupePlanner.plan(one).plan.operations + DedupePlanner.plan(two).plan.operations
            guard !operations.isEmpty else { continue }
            measured.deleting += 1
            measured.rowsDeleted += Set(operations.map(\.loser)).count
            if let change = Oracle.readerViewChange(one, operations) ?? Oracle.readerViewChange(two, operations) {
                measured.changing += 1
                if measured.first == nil { measured.first = "group \(index): \(change)" }
            }
        }
        return measured
    }

    /// The generators with a legacy share of 0, 10, 50 and 100 percent, over 40,000 groups each: the number of groups in
    /// which the union of two devices' plans changes what a reader may show, and the rows the union deletes, **as
    /// measured** and accepted (option (c)). With no legacy row nothing changes, as oracles A to C say. The pins were
    /// re-measured once, when the test generator began to mix its seed (pklnx/dokumentum-legacy#378, `SeededGenerator.init(seed:)`): each seed
    /// now names a start far apart on the generator's cycle instead of the same stream shifted. The plan's table
    /// (rev 4, 2.2) gave 223, 1,018 and 1,785 groups: it was measured with the old subset check **and the old, unmixed
    /// generator**; the strict check (equality, open point 1) on the mixed stream finds more of the same kind. A
    /// planner change that moves a number fails here. 4c's trash clause of the keepers' `instanceID` (pklnx/dokumentum-legacy#388) moved the
    /// rows deleted by 0, 1, 1 and 2 (from 40,983, 40,964, 41,598 and 42,094): it defers a trashed row where a row of
    /// the keepers' `instanceID` trashed an hour earlier stays. The groups that change did not move.
    /// The exact pins also follow from how the standard library maps a 64-bit draw to a range (`Int.random`,
    /// `Bool.random`, `randomElement`): a toolchain update on the Mac or the Linux runner can move them with no code
    /// change. If only these pins fail, re-measure here, re-pin, and say so in the PR. Every other number in the
    /// dedupe tests is a threshold that a changed stream moves only within its bounds.
    /// Counter-proof: without the rounding in `legacyViews`, every share finds 0 groups.
    @Test(arguments: [(0, 0, 40_983), (10, 244, 40_963), (50, 1_142, 41_597), (100, 1_938, 42_092)])
    func theLegacyResidualIsTheMeasuredOne(legacyShare: Int, changing: Int, rowsDeleted: Int) {
        let measured = Self.runLegacyOracle(legacyShare: legacyShare)
        #expect(measured.changing == changing, "\(legacyShare) %: \(measured)")
        #expect(measured.rowsDeleted == rowsDeleted, "\(legacyShare) %: \(measured)")
        #expect(measured.deleting > 15_000, "\(legacyShare) %: the devices delete in \(measured.deleting) groups")
    }

    // MARK: The clock-rule edit, as named cases

    /// What the union of two devices' plans does to the user's edit.
    enum Outcome: Hashable, Sendable, CustomStringConvertible {
        /// Neither device's view changes.
        case noChange
        /// The device that showed the stale legacy copy over the edit shows the edit after the union: not a loss.
        case editComesToTheFront
        /// The edited copy is deleted and a reader shows the legacy copy again: the removal comes back.
        case editIsLost
        /// Anything else: no case has it.
        case other(String)

        var description: String {
            switch self {
            case .noChange: "no change"
            case .editComesToTheFront: "the edit comes to the front"
            case .editIsLost: "the edit is lost"
            case .other(let detail): "other: \(detail)"
            }
        }
    }

    /// One case of the clock-rule edit (plan rev 4, 2.2, "The clock-rule edit, measured"). B is a legacy copy, written
    /// on device `legacyWriter` with a full-precision date; the other device reads it one millisecond later. The user
    /// edits A, the other copy of B's `instanceID`, on device `editor`, whose clock is an hour behind: the clock rule
    /// (`CopyDates.writeDate`) writes A exactly one millisecond after B as the editor reads it.
    struct ClockRuleCase: Hashable, Sendable, CustomTestStringConvertible {
        enum Shape: String, Hashable, Sendable, CaseIterable {
            /// B and A are the only rows, one `instanceID`.
            case lonePair = "lone pair"
            /// K in instance 1 (shown, with what B holds); B and A in instance 2 (the plan review's probe).
            case keeperInstance = "keeper instance"
        }

        enum Edit: String, Hashable, Sendable, CaseIterable {
            case removeTag, addNotes, favorite, clearNotes
        }

        var shape: Shape
        var legacyWriter: Int
        var editor: Int
        /// B's token is the smaller one.
        var legacyFirst: Bool
        var edit: Edit

        var testDescription: String {
            "\(shape.rawValue), B written on \(legacyWriter), edited on \(editor), "
                + "\(legacyFirst ? "B1/A2" : "B2/A1"), \(edit.rawValue)"
        }

        static let all: [ClockRuleCase] = Shape.allCases.flatMap { shape in
            [1, 2].flatMap { writer in
                [1, 2].flatMap { editor in
                    [true, false].flatMap { legacyFirst in
                        Edit.allCases.map {
                            ClockRuleCase(
                                shape: shape, legacyWriter: writer, editor: editor, legacyFirst: legacyFirst, edit: $0)
                        }
                    }
                }
            }
        }

        /// The measured outcome of each case. Both need B's smaller token and the edit made on the device that wrote B:
        /// that device writes A one millisecond after B's full-precision date, and the other device reads B one
        /// millisecond later, which ties it with A, so it shows B over the edit. **The 4 losses** are the lone pair with a
        /// removal (a tag, the notes): B is the keeper, the other device deletes A as a hidden row, and the removal comes
        /// back. **The 8 cases where the edit comes to the front** are the keeper-instance shape, any edit: the union
        /// deletes B, so the device that showed B shows the edit. Every other case changes nothing.
        var expected: Outcome {
            let removal = edit == .removeTag || edit == .clearNotes
            switch shape {
            case .lonePair:
                return legacyFirst && legacyWriter == editor && removal ? .editIsLost : .noChange
            case .keeperInstance:
                return legacyFirst && legacyWriter == editor ? .editComesToTheFront : .noChange
            }
        }

        static let epoch = DedupeFixture.epoch
        static let tag = uuid(71)

        /// B's `modifiedAt` as `device` reads it: the full-precision value on the device that wrote it, one millisecond
        /// later on the other.
        func legacyDate(on device: Int) -> Date {
            device == legacyWriter
                ? Self.epoch.addingTimeInterval(0.000_7)
                : CopyDates.date(milliseconds: SavedViewOrder.milliseconds(Self.epoch) + 1)
        }

        /// The edited copy A, the legacy copy B, and in the keeper-instance shape the keeper K, as `device` sees them.
        func view(on device: Int) -> [Row] {
            let editDate = CopyDates.writeDate(
                now: Self.epoch.addingTimeInterval(-3_600), latestCopy: legacyDate(on: editor))
            let instance = shape == .lonePair ? 1 : 2
            let legacy = DedupeFixture.row(2, instance: instance, token: legacyFirst ? 1 : 2) {
                $0.tags = [Self.tag]
                $0.notes = edit == .clearNotes ? "old" : ""
                $0.modifiedAt = legacyDate(on: device)
            }
            let edited = DedupeFixture.row(3, instance: instance, token: legacyFirst ? 2 : 1) {
                $0.tags = edit == .removeTag ? [] : [Self.tag]
                $0.notes = edit == .addNotes ? "mine" : ""
                $0.isFavorite = edit == .favorite
                $0.modifiedAt = editDate
            }
            guard shape == .keeperInstance else { return [legacy, edited] }
            let keeper = DedupeFixture.row(1, instance: 1, token: 1) {
                $0.tags = [Self.tag]
                $0.notes = edit == .clearNotes ? "old" : ""
                $0.modifiedAt = Self.epoch.addingTimeInterval(-60)
            }
            return [keeper, legacy, edited]
        }
    }

    /// What a reader may show for the edited copy's entry on `view` once `operations` are applied: the rows it may show
    /// for that `instanceID`, or, if none is left, for the keepers' `instanceID` 1.
    static func shownForTheEdit(_ view: [Row], after operations: [DedupeOperation<Int>]) -> Set<Oracle.Shown> {
        let losers = Set(operations.map(\.loser))
        let left = view.filter { !losers.contains($0.key) }
        guard let edited = view.first(where: { $0.key == 3 }) else { return [] }
        let entry = left.filter { $0.instanceID == edited.instanceID }
        return Set(
            Oracle.mayShow(entry.isEmpty ? left.filter { $0.instanceID == uuid(1) } : entry).map(Oracle.Shown.init))
    }

    /// The outcome of one case: both devices plan their own view, and the union of both plans' deletes applies.
    static func outcome(of testCase: ClockRuleCase) -> Outcome {
        let views = [testCase.view(on: 1), testCase.view(on: 2)]
        let operations = views.flatMap { DedupePlanner.plan($0).plan.operations }
        guard let editedRow = views[0].first(where: { $0.key == 3 }) else { return .other("no edited row") }
        let edit = Oracle.Shown(editedRow)
        let changed = views.contains { Oracle.readerViewChange($0, operations) != nil }
        if operations.contains(where: { $0.loser == 3 }) {
            // The removal comes back: no view shows the edit any more.
            let shownAfter = views.map { Self.shownForTheEdit($0, after: operations) }
            guard changed, shownAfter.allSatisfy({ !$0.contains(edit) && !$0.isEmpty }) else {
                return .other("the edited row goes, and a reader still shows the edit, or nothing")
            }
            return .editIsLost
        }
        guard changed else { return .noChange }
        // The edit comes to the front: a view showed another copy before, and every view shows the edit alone after.
        let shownBefore = views.map { Self.shownForTheEdit($0, after: []) }
        let shownAfter = views.map { Self.shownForTheEdit($0, after: operations) }
        guard shownBefore.contains(where: { $0 != [edit] }), shownAfter.allSatisfy({ $0 == [edit] }) else {
            return .other("a reader's view changed, and not to the edit")
        }
        return .editComesToTheFront
    }

    /// Each of the 64 cases has its measured outcome (plan rev 4, 2.2: in the lone pair 4 of 32 lose the edit, in the
    /// keeper-instance shape 8 of 32 bring it to the front, the rest change nothing). Counter-proof: with the other
    /// device reading B at the writer's millisecond (no rounding), the 4 losses and the 8 become "no change".
    @Test(arguments: ClockRuleCase.all) func theClockRuleEditHasItsMeasuredOutcome(_ testCase: ClockRuleCase) {
        #expect(Self.outcome(of: testCase) == testCase.expected)
    }

    /// The table's totals, so a case list that loses its cases cannot pass: 64 cases, 4 losses, 8 brought to the front.
    @Test func theCasesCoverTheMeasuredTotals() {
        let expected = ClockRuleCase.all.map(\.expected)
        #expect(ClockRuleCase.all.count == 64)
        #expect(Set(ClockRuleCase.all).count == 64)
        #expect(expected.filter { $0 == .editIsLost }.count == 4)
        #expect(expected.filter { $0 == .editComesToTheFront }.count == 8)
    }
}
