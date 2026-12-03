import DokumentumKit
import Foundation
import Testing

/// Test 9 of pklnx/dokumentum-legacy#336: 500 seeds of random groups and views. Both devices plan; the union applies with delete-wins; a
/// minimal row survives, and **for every deleted row some survivor holds what it held**; the plans break no invariant
/// and do not depend on the input order; dates never change which row is the keeper, and they may decide whether a
/// pair is deferred; a second plan is empty (I7); and a group that meets every condition ends as exactly one row. The
/// rows vary in `deletedAt`, `fileSize`, an unknown processing state, one or two tags, and `modifiedAt`. A second test,
/// the reader-view oracle, checks that no plan changes what a reader may show.
struct DedupePropertyTests {
    typealias Row = DedupeRow

    /// One record of a group: where it stands in the order, and what it holds.
    struct Record {
        var instance: Int
        var token: Int?
        var modified: Date
        var edit: (inout Row) -> Void
    }

    static let modifiedDates =
        DedupeFixture.awkwardDates + [
            DedupeFixture.epoch.addingTimeInterval(-60), DedupeFixture.epoch.addingTimeInterval(60),
        ]

    static func records(_ generator: inout SeededGenerator, equal: Bool) -> [Record] {
        let (tag, other) = (uuid(31), uuid(32))
        let trashed = DedupeFixture.epoch.addingTimeInterval(86_400)
        let kinds: [(inout Row) -> Void] = [
            { _ in }, { _ in }, { _ in }, { $0.tags = [tag] }, { $0.tags = [tag, other] }, { $0.title = "other" },
            { $0.deletedAt = trashed }, { $0.deletedAt = trashed.addingTimeInterval(3_600) },
            { $0.deletedAt = trashed.addingTimeInterval(-3_600) }, { $0.fileSize = 0 },
            {
                $0.processingStateRaw = "v9"
                $0.textSourceRaw = ""
            },
            {
                $0.processingStateRaw = "processing"
                $0.textSourceRaw = ""
            }, { $0.contentHash = "" },
            { $0.linkedBlobs = [.file, .text] }, { $0.notes = "mine" }, { $0.hasDanglingReference = true },
            {
                $0.processingStateRaw = "pending"
                $0.textSourceRaw = ""
                $0.pageCount = 0
            },
        ]
        return (0..<Int.random(in: 2...6, using: &generator)).map { _ in
            Record(
                instance: Int.random(in: 1...3, using: &generator),
                token: Bool.random(using: &generator) ? Int.random(in: 1...3, using: &generator) : nil,
                modified: Self.modifiedDates.randomElement(using: &generator)!,
                edit: equal ? { _ in } : kinds.randomElement(using: &generator)!)
        }
    }

    @Test(arguments: 0..<500) func randomGroupsAndViewsKeepTheInvariants(seed: Int) throws {
        var generator = SeededGenerator(seed: seed)
        let equal = seed % 3 == 0
        let records = Self.records(&generator, equal: equal)
        let truth = records.enumerated().map { key, record in
            DedupeFixture.row(key, instance: record.instance, token: record.token) {
                record.edit(&$0)
                $0.modifiedAt = record.modified
            }
        }
        func isMinimal(_ row: Row, in rows: [Row]) -> Bool {
            !rows.contains { CopyOrder.precedes($0.orderCopy, row.orderCopy) }
        }

        // Two devices: each sees a non-empty part of the group, and may hold a stale `nil` where the other holds a token.
        var failed = false
        var heldFailed = false
        var doomed: Set<Int> = []
        var union: Set<Int> = []
        var views: [[Row]] = []
        for _ in 0..<2 {
            var view = truth.filter { _ in Int.random(in: 0..<4, using: &generator) != 0 }
            if view.isEmpty { view = [truth[0]] }
            view = view.map { row in
                var seen = row
                if Int.random(in: 0..<4, using: &generator) == 0 { seen.tiebreaker = nil }
                return seen
            }
            views.append(view)
            union.formUnion(view.map(\.key))
            let outcome = DedupePlanner.plan(view)
            doomed.formUnion(outcome.plan.operations.map(\.loser))

            // No invariant breaks, on the view the plan was made on.
            let after = outcome.plan.apply(to: view)
            expectOnce(after.skipped.isEmpty, "seed \(seed): an operation was skipped", failed: &failed)
            let broken = DedupeInvariants.violations(before: view, plan: outcome.plan, after: after.rows)
            expectOnce(broken.isEmpty, "seed \(seed): \(broken.prefix(3))", failed: &failed)
            // I7: the plan applied, a second plan has nothing left to do.
            expectOnce(
                DedupePlanner.plan(after.rows).plan.isEmpty, "seed \(seed): a second plan deletes", failed: &failed)
            // The input order changes nothing.
            expectOnce(
                DedupePlanner.plan(view.shuffled(using: &generator)) == outcome,
                "seed \(seed): the input order decided",
                failed: &failed)
            // Dates never change which row is the keeper, and they may decide whether a pair is deferred. `createdAt`
            // is never read. Whatever the dates, every operation names the keeper that the date-free order names.
            expectOnce(
                outcome.plan.operations.allSatisfy { DedupeFixture.namedKeeper(of: $0.loser, in: view) == $0.keeper },
                "seed \(seed): an operation names a keeper the date-free order does not", failed: &failed)
            let moved = view.map { row -> Row in
                var copy = row
                copy.createdAt = DedupeFixture.awkwardDates.randomElement(using: &generator)!
                return copy
            }
            expectOnce(DedupePlanner.plan(moved) == outcome, "seed \(seed): createdAt decided", failed: &failed)
            if equal {
                let redated = view.map { row -> Row in
                    var copy = row
                    copy.modifiedAt = Self.modifiedDates.randomElement(using: &generator)!
                    return copy
                }
                expectOnce(
                    DedupePlanner.plan(redated) == outcome, "seed \(seed): a date decided among equal rows",
                    failed: &failed)
            }
        }

        // The union with delete-wins: at least one row, and every minimal row of the union (by the real tokens) stays.
        let unionRows = truth.filter { union.contains($0.key) }
        let survivors = union.subtracting(doomed)
        expectOnce(!survivors.isEmpty, "seed \(seed): every copy deleted", failed: &failed)
        for row in unionRows where isMinimal(row, in: unionRows) {
            expectOnce(survivors.contains(row.key), "seed \(seed): a minimal row was deleted", failed: &failed)
        }

        // The main claim: for every deleted row, some survivor of the union holds what it held.
        for key in doomed.sorted() {
            let gone = truth[key]
            expectOnce(
                survivors.contains { DedupeFixture.holds(truth[$0], gone) },
                "seed \(seed): no survivor holds what row \(key) held", failed: &heldFailed)
        }

        // The full view, every condition met and one minimal row: exactly one row remains.
        if equal {
            let full = DedupePlanner.plan(truth)
            let minimal = truth.filter { isMinimal($0, in: truth) }
            let remaining = full.plan.apply(to: truth).rows
            if minimal.count == 1 {
                expectOnce(
                    remaining.map(\.key) == minimal.map(\.key), "seed \(seed): not reduced to the one minimal row",
                    failed: &failed)
                expectOnce(full.counts.isZero, "seed \(seed): counted a deferral", failed: &failed)
            } else {
                expectOnce(remaining.count >= minimal.count, "seed \(seed): a minimal row went", failed: &failed)
            }
        }
    }

    // MARK: The reader-view oracle (second review of pklnx/dokumentum-legacy#355, B1)

    /// What a reader shows of a row: the user fields and the tags, whether it is in the Trash, and its bytes. How long it
    /// stays in the Trash is checked apart (`readerViewChange`), because a later trash date is allowed.
    struct Shown: Hashable {
        var tags: Set<UUID>
        var title: String
        var documentDate: Date
        var isInbox: Bool
        var correspondent: UUID?
        var documentType: UUID?
        var notes: String
        var isFavorite: Bool
        var deadline: [String]
        var deadlineDates: [Date?]
        var archiveSerialNumber: Int
        var trashed: Bool
        var contentHash: String

        init(_ row: Row) {
            tags = row.tags
            title = row.title
            documentDate = row.documentDate
            isInbox = row.isInbox
            correspondent = row.correspondent
            documentType = row.documentType
            notes = row.notes
            isFavorite = row.isFavorite
            deadline = [row.deadlineDay, row.deadlineLabel, row.deadlineDismissedDay]
            deadlineDates = [row.deadlineSetAt, row.deadlineDoneAt]
            archiveSerialNumber = row.archiveSerialNumber
            trashed = row.deletedAt != nil
            contentHash = row.contentHash
        }
    }

    /// The rows a reader may show among `rows` (one `instanceID`): those that `CopyOrder.pick` puts first when each is
    /// listed first, so every row of a tie counts.
    static func mayShow(_ rows: [Row]) -> [Row] {
        rows.filter { row in
            let listed = [row] + rows.filter { $0.key != row.key }
            return CopyOrder.pick(
                listed.map {
                    CopyOrder.Copy(instanceID: $0.instanceID, modifiedAt: $0.modifiedAt, tiebreaker: $0.tiebreaker)
                }
            ) == 0
        }
    }

    /// Whether `plan` changes what a reader may show, in the oracle's words: for every `instanceID` that loses rows,
    /// what a reader may show after must **equal** what it may have shown before (the sets of what is shown, not a
    /// subset); and if the entry vanishes, what it may have shown must equal what a reader may show for the keeper's
    /// `instanceID` afterwards. And no entry leaves the
    /// Trash sooner: a trashed row shown afterwards was trashed no earlier than every deleted row that was shown. The
    /// failure, or `nil`.
    ///
    /// `vanishedDatesOf`, if given, limits the trash date of a vanished entry to the shown rows it names: the union of
    /// the live plan and a previous rule's plan keeps that date only where the live plan, which holds 4c's trash clause
    /// of the keepers' `instanceID` (pklnx/dokumentum-legacy#388), deleted the shown row (`DedupePlannerChangeTests`). Everything else is
    /// checked as always.
    static func readerViewChange(
        _ rows: [Row], _ operations: [DedupeOperation<Int>], vanishedDatesOf checked: Set<Int>? = nil
    ) -> String? {
        let losers = Set(operations.map(\.loser))
        let after = rows.filter { !losers.contains($0.key) }
        let keeperOf = Dictionary(operations.map { ($0.loser, $0.keeper) }, uniquingKeysWith: { first, _ in first })
        for instance in Set(rows.map(\.instanceID)).sorted(by: { $0.uuidString < $1.uuidString }) {
            let before = rows.filter { $0.instanceID == instance }
            let left = after.filter { $0.instanceID == instance }
            guard left.count < before.count else { continue }
            let shownBefore = Set(Self.mayShow(before).map(Shown.init))
            let goneShown = Self.mayShow(before).filter { losers.contains($0.key) }
            func retentionIsKept(_ shownAfter: [Row], of goneShown: [Row]) -> Bool {
                shownAfter.allSatisfy { now in
                    goneShown.allSatisfy { gone in
                        guard let goneDate = gone.deletedAt, let nowDate = now.deletedAt else { return true }
                        return nowDate >= goneDate
                    }
                }
            }
            if !left.isEmpty {
                // Equality, not a subset (open point 1 of pklnx/dokumentum-legacy#355, first review N1 of the fifth delta and N2 of the sixth):
                // a delete that takes away a state a reader could show is a change too.
                if Set(Self.mayShow(left).map(Shown.init)) != shownBefore {
                    return "instance \(instance): what a reader may show after the plan is not what it may have shown"
                }
                if !retentionIsKept(Self.mayShow(left), of: goneShown) {
                    return "instance \(instance): leaves the Trash sooner"
                }
                continue
            }
            for gone in Self.mayShow(before) {
                guard let keeperKey = keeperOf[gone.key], let keeper = rows.first(where: { $0.key == keeperKey }) else {
                    return "row \(gone.key) was deleted without a keeper"
                }
                let shownRows = Self.mayShow(after.filter { $0.instanceID == keeper.instanceID })
                if Set(shownRows.map(Shown.init)) != shownBefore {
                    return "instance \(instance) vanished, and its keeper's instance shows other data"
                }
                if !retentionIsKept(shownRows, of: goneShown.filter { checked?.contains($0.key) ?? true }) {
                    return "instance \(instance) vanished, and its keeper's instance leaves the Trash sooner"
                }
            }
        }
        return nil
    }

    /// The trash date of the oracle's trashed rows; some are trashed an hour earlier.
    static let trashed = DedupeFixture.epoch.addingTimeInterval(86_400)

    /// Whether some `instanceID` of `rows` holds a live and a trashed row, two trashed rows with different dates, and two
    /// rows with different bytes: the reach of the oracle's generator for what a reader shows beyond the user data.
    static func reach(_ rows: [Row]) -> (mixedTrash: Bool, trashDates: Bool, hashes: Bool) {
        let instances = Dictionary(grouping: rows, by: \.instanceID).values
        return (
            instances.contains { rows in rows.contains { $0.deletedAt == nil } && rows.contains { $0.deletedAt != nil }
            },
            instances.contains { Set($0.compactMap(\.deletedAt)).count > 1 },
            instances.contains { Set($0.map(\.contentHash)).count > 1 }
        )
    }

    /// One random group for the oracle: 2 to 6 rows of up to three `instanceID`s, tokens 1 to 3 or `nil`, dates a
    /// minute apart or within one millisecond, and a tag, notes, both, a row being processed (it stays), a row in the
    /// Trash (at one date, or an hour earlier), or a row with other bytes.
    static func oracleGroup(_ generator: inout SeededGenerator) -> [Row] {
        let (tag, other) = (uuid(71), uuid(72))
        let offsets = [-60, 0, 0.000_2, 30, 60]
        let kinds: [(inout Row) -> Void] = [
            { _ in }, { _ in }, { $0.tags = [tag] }, { $0.tags = [tag, other] }, { $0.notes = "mine" },
            {
                $0.tags = [tag]
                $0.notes = "mine"
            },
            { $0.isFavorite = true }, { $0.processingStateRaw = "processing" },
            {
                $0.processingStateRaw = "processing"
                $0.tags = [tag]
            },
            { $0.deletedAt = Self.trashed }, { $0.deletedAt = Self.trashed.addingTimeInterval(-3_600) },
            {
                $0.deletedAt = Self.trashed.addingTimeInterval(-3_600)
                $0.processingStateRaw = "processing"
            },
            { $0.contentHash = "other" },
        ]
        return (0..<Int.random(in: 2...6, using: &generator)).map { key in
            let instance = Int.random(in: 1...3, using: &generator)
            let token = Int.random(in: 0...3, using: &generator)
            let kind = kinds.randomElement(using: &generator)!
            let offset = offsets.randomElement(using: &generator)!
            return DedupeFixture.row(key, instance: instance, token: token == 0 ? nil : token) {
                kind(&$0)
                $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(offset)
            }
        }
    }

    /// Whether `rows` has the shape of probe (f), in the oracle's words: a row L that is the only row of its
    /// `instanceID` and holds what every minimal row holds, while a reader may show for the keepers' (smallest)
    /// `instanceID` a row that is not minimal and differs from L.
    static func hasTheShapeOfProbeF(_ rows: [Row]) -> Bool {
        guard let smallest = rows.map(\.instanceID).min(by: { $0.uuidString < $1.uuidString }) else { return false }
        let minimal = rows.filter { row in !rows.contains { CopyOrder.precedes($0.orderCopy, row.orderCopy) } }
        let shownForKeepers = Self.mayShow(rows.filter { $0.instanceID == smallest })
        return rows.contains { loser in
            loser.instanceID != smallest && rows.filter { $0.instanceID == loser.instanceID }.count == 1
                && minimal.allSatisfy { Shown($0) == Shown(loser) }
                && shownForKeepers.contains { shown in
                    !minimal.contains { $0.key == shown.key } && Shown(shown) != Shown(loser)
                }
        }
    }

    /// The oracle over `count` random groups: how many plans delete, how many change what a reader may show (with the
    /// first such group), and how many groups have the shape of probe (f).
    static func runOracle(
        groups count: Int
    ) -> (
        deleting: Int, changing: Int, shapeF: Int, reach: (mixedTrash: Int, trashDates: Int, hashes: Int),
        first: String?
    ) {
        var generator = SeededGenerator(seed: 355)
        var (deleting, changing, shapeF) = (0, 0, 0)
        var reach = (mixedTrash: 0, trashDates: 0, hashes: 0)
        var first: String?
        for index in 0..<count {
            let rows = Self.oracleGroup(&generator)
            if Self.hasTheShapeOfProbeF(rows) { shapeF += 1 }
            let reached = Self.reach(rows)
            if reached.mixedTrash { reach.mixedTrash += 1 }
            if reached.trashDates { reach.trashDates += 1 }
            if reached.hashes { reach.hashes += 1 }
            let plan = DedupePlanner.plan(rows).plan
            guard !plan.isEmpty else { continue }
            deleting += 1
            if let change = Self.readerViewChange(rows, plan.operations) {
                changing += 1
                if first == nil { first = "group \(index): \(change)" }
            }
        }
        return (deleting, changing, shapeF, reach, first)
    }

    /// The reader-view oracle: over 40,000 random groups, no plan changes what a reader may show for an `instanceID`
    /// (the user data, the trash state, a trash date not earlier, the bytes), and where an entry vanishes, the keeper's
    /// `instanceID` shows what it showed. The generator reaches probe (f)
    /// (a keeper's `instanceID` that shows another row than the keeper) and deletes in many groups.
    @Test func noPlanChangesWhatAReaderMayShow() {
        let result = Self.runOracle(groups: 40_000)
        #expect(result.changing == 0, "\(result.changing) groups, first: \(result.first ?? "")")
        #expect(result.deleting > 4_000, "the generator deletes in \(result.deleting) groups")
        #expect(result.shapeF > 100, "the generator reaches probe (f) in \(result.shapeF) groups")
        #expect(result.reach.mixedTrash > 1_000, "mixed trash in one instanceID: \(result.reach.mixedTrash) groups")
        #expect(result.reach.trashDates > 1_000, "two trash dates in one instanceID: \(result.reach.trashDates) groups")
        #expect(result.reach.hashes > 1_000, "two hashes in one instanceID: \(result.reach.hashes) groups")
    }

    // MARK: The I7 oracle (fourth delta review of pklnx/dokumentum-legacy#355, first review, B1)

    /// Whether `rows` has the shape of the first review's I7 case, in the oracle's words: a row L that a reader may
    /// show for its `instanceID` (not the smallest) and that holds what every minimal row and every row shown for the
    /// smallest `instanceID` hold, beside a sibling X that is not shown, differs from L and holds no more than L.
    static func hasTheShapeOfTheI7Case(_ rows: [Row]) -> Bool {
        guard let smallest = rows.map(\.instanceID).min(by: { $0.uuidString < $1.uuidString }) else { return false }
        let minimal = rows.filter { row in !rows.contains { CopyOrder.precedes($0.orderCopy, row.orderCopy) } }
        let shownForKeepers = Self.mayShow(rows.filter { $0.instanceID == smallest })
        return rows.contains { loser in
            let instance = rows.filter { $0.instanceID == loser.instanceID }
            let shown = Self.mayShow(instance)
            return loser.instanceID != smallest && shown.contains { $0.key == loser.key }
                && (minimal + shownForKeepers).allSatisfy { Shown($0) == Shown(loser) }
                && instance.contains { other in
                    !shown.contains { $0.key == other.key } && Shown(other) != Shown(loser)
                        && other.tags.isSubset(of: loser.tags) && (other.notes.isEmpty || other.notes == loser.notes)
                        && (!other.isFavorite || loser.isFavorite)
                }
        }
    }

    /// I7 over `count` random groups of the reader-view generator: the plan applied, a second plan must be empty.
    static func runI7Oracle(groups count: Int) -> (deleting: Int, secondPlans: Int, shapeI7: Int, first: String?) {
        var generator = SeededGenerator(seed: 355)
        var (deleting, secondPlans, shapeI7) = (0, 0, 0)
        var first: String?
        for index in 0..<count {
            let rows = Self.oracleGroup(&generator)
            if Self.hasTheShapeOfTheI7Case(rows) { shapeI7 += 1 }
            let plan = DedupePlanner.plan(rows).plan
            guard !plan.isEmpty else { continue }
            deleting += 1
            let second = DedupePlanner.plan(plan.apply(to: rows).rows).plan
            if !second.isEmpty {
                secondPlans += 1
                if first == nil { first = "group \(index): a second plan deletes \(second.operations.map(\.loser))" }
            }
        }
        return (deleting, secondPlans, shapeI7, first)
    }

    /// I7 as it holds: over 40,000 random groups, the plan applied, a second plan has nothing to do. The generator
    /// reaches the first review's case (a shown row beside a sibling that differs and may go).
    @Test func aSecondPlanIsEmpty() {
        let result = Self.runI7Oracle(groups: 40_000)
        #expect(result.secondPlans == 0, "\(result.secondPlans) groups, first: \(result.first ?? "")")
        #expect(result.deleting > 4_000, "the generator deletes in \(result.deleting) groups")
        #expect(result.shapeI7 > 100, "the generator reaches the I7 case in \(result.shapeI7) groups")
    }

    // MARK: The two-device oracle (second review of pklnx/dokumentum-legacy#355, B1)

    /// How one device's view can differ from the true rows: one row still downloading its file, one still being
    /// processed, or one that has not arrived. Every value a device has is the true one. The oracle runs with the first
    /// two only: a row that has not arrived is a residual for #38, bounded by the settle like a legacy date read one
    /// millisecond apart and an edit not yet received; no rule that reads only the view can avoid it, and
    /// `DedupeShownCopyTests.aRowThatHasNotArrivedIsTheResidual` pins it.
    enum Lag: CaseIterable {
        case none, downloading, processing, missing
    }

    /// `rows` as a device with `lag` on the row at `index` sees them.
    static func view(of rows: [Row], _ lag: Lag, at index: Int) -> [Row] {
        switch lag {
        case .none: return rows
        case .missing: return rows.filter { $0.key != rows[index].key }
        case .downloading, .processing:
            var view = rows
            if lag == .downloading {
                view[index].linkedBlobs.remove(.file)
            } else {
                view[index].processingStateRaw = "processing"
            }
            return view
        }
    }

    /// Whether the true `rows` have the shape of the second review's split with the row at `busy` lagging on one
    /// device, in the oracle's words: the lagging row S shares its `instanceID` (not the smallest) with a row L that a
    /// reader may show and that holds what S holds and what every minimal row holds, while a reader may show for the
    /// smallest `instanceID` a row that differs from L.
    static func hasTheShapeOfTheSplit(_ rows: [Row], busy: Int) -> Bool {
        guard let smallest = rows.map(\.instanceID).min(by: { $0.uuidString < $1.uuidString }) else { return false }
        let lagging = rows[busy]
        guard lagging.instanceID != smallest else { return false }
        let minimal = rows.filter { row in !rows.contains { CopyOrder.precedes($0.orderCopy, row.orderCopy) } }
        let shownForKeepers = Self.mayShow(rows.filter { $0.instanceID == smallest })
        return Self.mayShow(rows.filter { $0.instanceID == lagging.instanceID }).contains { shown in
            shown.key != lagging.key && Shown(shown) == Shown(lagging)
                && minimal.allSatisfy { Shown($0) == Shown(shown) }
                && shownForKeepers.contains { Shown($0) != Shown(shown) }
        }
    }

    /// A group shaped for the split, half of the two-device oracle's groups: instance 1 holds a plain row with token 1
    /// and a second row of a random kind and date; instance 2 holds two or three rows, mostly plain; sometimes
    /// instance 3 holds one more. The lagging row is mostly one of instance 2.
    static func splitProneGroup(_ generator: inout SeededGenerator) -> (rows: [Row], busy: Int) {
        let template = Self.oracleGroup(&generator)
        let offsets = [-60, 0, 0.000_2, 30, 60]
        func dated(_ row: Row) -> Row {
            var copy = row
            copy.modifiedAt = DedupeFixture.epoch.addingTimeInterval(offsets.randomElement(using: &generator)!)
            return copy
        }
        var rows = [dated(DedupeFixture.row(0, instance: 1, token: 1))]
        var second = template[0]
        second.key = 1
        second.instanceID = uuid(1)
        second.tiebreaker = uuid(9_000 + Int.random(in: 2...3, using: &generator))
        rows.append(dated(second))
        let plain = Bool.random(using: &generator)
        var instanceTwo: [Int] = []
        for _ in 0..<Int.random(in: 2...3, using: &generator) {
            let token = Int.random(in: 0...3, using: &generator)
            var row = DedupeFixture.row(rows.count, instance: 2, token: token == 0 ? nil : token)
            if !plain && Int.random(in: 0..<3, using: &generator) == 0 { row.tags = [uuid(71)] }
            instanceTwo.append(rows.count)
            rows.append(dated(row))
        }
        if Int.random(in: 0..<3, using: &generator) == 0 {
            var row = template[template.count - 1]
            row.key = rows.count
            row.instanceID = uuid(3)
            rows.append(dated(row))
        }
        let anyRow = Int.random(in: 0..<4, using: &generator) == 0
        let busy =
            anyRow ? rows.indices.randomElement(using: &generator)! : instanceTwo.randomElement(using: &generator)!
        return (rows, busy)
    }

    /// Two devices over `count` random groups: each device plans its own view, and the union of both plans' deletes
    /// applies to the true rows; what a reader may show must not change. The first device has one row downloading or
    /// processing; the second sees the true rows or lags in another row. Half the groups come from the reader-view
    /// generator, half from `splitProneGroup`. Also counts the groups in which the second review's split can happen,
    /// by the lag that triggers it.
    static func runTwoDeviceOracle(
        groups count: Int, lags allowed: [Lag] = [.none, .downloading, .processing]
    ) -> (deleting: Int, changing: Int, splitDownloading: Int, splitProcessing: Int, first: String?) {
        var generator = SeededGenerator(seed: 356)
        var (deleting, changing, splitDownloading, splitProcessing) = (0, 0, 0, 0)
        var first: String?
        for index in 0..<count {
            var rows: [Row]
            var busy: Int?
            if index % 2 == 0 {
                rows = Self.oracleGroup(&generator)
            } else {
                (rows, busy) = Self.splitProneGroup(&generator)
            }
            // The first device always lags in one way; the second may see the true rows.
            let lags = [allowed.filter { $0 != .none }, allowed].enumerated().map { device, choices in
                (
                    choices.randomElement(using: &generator)!,
                    device == 0 && busy != nil ? busy! : Int.random(in: 0..<rows.count, using: &generator)
                )
            }
            for (lag, other) in [(lags[0], lags[1]), (lags[1], lags[0])]
            where other.0 == .none && Self.hasTheShapeOfTheSplit(rows, busy: lag.1) {
                if lag.0 == .downloading { splitDownloading += 1 }
                if lag.0 == .processing { splitProcessing += 1 }
            }
            let operations = lags.flatMap { DedupePlanner.plan(Self.view(of: rows, $0.0, at: $0.1)).plan.operations }
            guard !operations.isEmpty else { continue }
            deleting += 1
            if let change = Self.readerViewChange(rows, operations) {
                changing += 1
                if first == nil { first = "group \(index): \(change)" }
            }
        }
        return (deleting, changing, splitDownloading, splitProcessing, first)
    }

    /// A group aimed at the trash-date gap of pklnx/dokumentum-legacy#388 (plan, section 1, case (b)), with the rows that lag on one device:
    /// every row is trashed, at one date or an hour earlier. Instance 1 holds the keeper k (token 1, the oldest
    /// `modifiedAt`, trashed at the later date, so every row may pass condition 5 against it) and three rows of
    /// distinct `modifiedAt`, each plain, being processed or of another source; instance 2 holds one or two rows. The
    /// lagging row is a plain one of instance 1's three where there is one. Where a row of instance 1 trashed earlier
    /// stays on both devices and the lagging row stays on one only, the union of two plans can delete every row shown
    /// for instance 1 and the entry of instance 2 with it, and a reader then shows the row trashed earlier.
    ///
    /// With `sibling` (B1 of the first review of pklnx/dokumentum-legacy#401), instance 2 always holds two rows, both trashed at the later
    /// date: the first edited later, so it is the one shown, and its sibling plain (one chance in two), being processed
    /// or of another source; a plain one of them lags too. Then a sibling of the
    /// deleted row of instance 2 can stay in the plan that deletes it, on one device or by one rule only. With
    /// `deadlines` (a source of views of the change test, the second review of pklnx/dokumentum-legacy#401, N3), each of instance 1's three
    /// rows carries a `deadlineDoneAt` with a chance of one in three, as in pklnx/dokumentum-legacy#388's shape. Without either, the draws are
    /// those of the generator before them.
    static func trashGapGroup(_ generator: inout SeededGenerator, sibling: Bool = false, deadlines: Bool = false) -> (
        rows: [Row], busy: [Int]
    ) {
        let dates = [Self.trashed.addingTimeInterval(-3_600), Self.trashed]
        var rows = [DedupeFixture.row(0, instance: 1, token: 1) { $0.deletedAt = Self.trashed }]
        var offsets: [Double] = [10, 20, 30]
        offsets.shuffle(using: &generator)
        for position in 1...3 {
            rows.append(
                DedupeFixture.row(position, instance: 1, token: position + 1) {
                    $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(offsets[position - 1])
                    $0.deletedAt = dates.randomElement(using: &generator)!
                    switch Int.random(in: 0..<3, using: &generator) {
                    case 0: break
                    case 1: $0.processingStateRaw = "processing"
                    default: $0.sourceRaw = "scan"
                    }
                    if deadlines && Int.random(in: 0..<3, using: &generator) == 0 {
                        $0.deadlineDoneAt = DedupeFixture.epoch.addingTimeInterval(7_200)
                    }
                })
        }
        for index in 0..<(sibling ? 2 : Int.random(in: 1...2, using: &generator)) {
            rows.append(
                DedupeFixture.row(rows.count, instance: 2, token: Int.random(in: 1...2, using: &generator)) {
                    guard sibling else {
                        $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(
                            Double(Int.random(in: 0...3, using: &generator) * 10))
                        $0.deletedAt = dates.randomElement(using: &generator)!
                        return
                    }
                    $0.modifiedAt = DedupeFixture.epoch.addingTimeInterval(
                        index == 0 ? Double(Int.random(in: 1...3, using: &generator) * 10) : 0)
                    $0.deletedAt = Self.trashed
                    guard index == 1 else { return }
                    switch Int.random(in: 0..<4, using: &generator) {
                    case 0, 1: break
                    case 2: $0.processingStateRaw = "processing"
                    default: $0.sourceRaw = "scan"
                    }
                })
        }
        func isPlain(_ position: Int) -> Bool {
            rows[position].processingStateRaw == "done" && rows[position].sourceRaw == "file"
        }
        let first = (1...3).filter(isPlain).randomElement(using: &generator)
        var busy = [first ?? Int.random(in: 1...3, using: &generator)]
        if sibling, let second = (4...5).filter(isPlain).randomElement(using: &generator) { busy.append(second) }
        return (rows, busy)
    }

    /// Two devices over `count` groups of `trashGapGroup`: the first device lags in the group's lagging rows (each a
    /// download or a processing run), the second sees the true rows. The union of both plans, applied to the true
    /// rows, must change nothing a reader may show. Also counts the groups in which the same two views, planned by the
    /// rule without 4c's trash clause of the keepers' `instanceID` (`DedupeFrozenRule388`), make the entry leave
    /// the Trash sooner, the reach of the generator, and among them those in which a plan deletes a row of instance 2
    /// and leaves a sibling of it, the reach of B1's shape.
    static func runTwoDeviceTrashGapOracle(groups count: Int, sibling: Bool = false) -> (
        deleting: Int, changing: Int, withoutTheTrashClause: Int, siblingStays: Int, first: String?
    ) {
        var generator = SeededGenerator(seed: sibling ? 3_883 : 3_881)
        var (deleting, changing, withoutTheTrashClause, siblingStays) = (0, 0, 0, 0)
        var first: String?
        for index in 0..<count {
            let (rows, busy) = Self.trashGapGroup(&generator, sibling: sibling)
            let lagging = busy.reduce(rows) { view, position in
                Self.view(of: view, Bool.random(using: &generator) ? .downloading : .processing, at: position)
            }
            let previous = [lagging, rows].map { DedupeFrozenRule388.plan($0).operations }
            if Self.readerViewChange(rows, previous.flatMap { $0 })?.contains("leaves the Trash sooner") == true {
                withoutTheTrashClause += 1
                let instanceTwo = rows.filter { $0.instanceID != rows[0].instanceID }.map(\.key)
                if previous.contains(where: { plan in
                    let losers = Set(plan.map(\.loser))
                    return instanceTwo.contains(where: losers.contains) && !instanceTwo.allSatisfy(losers.contains)
                }) {
                    siblingStays += 1
                }
            }
            let operations = [lagging, rows].flatMap { DedupePlanner.plan($0).plan.operations }
            guard !operations.isEmpty else { continue }
            deleting += 1
            if let change = Self.readerViewChange(rows, operations) {
                changing += 1
                if first == nil { first = "\(sibling ? "sibling " : "")gap group \(index): \(change)" }
            }
        }
        return (deleting, changing, withoutTheTrashClause, siblingStays, first)
    }

    /// The two-device oracle: over 40,000 random groups, the union of two devices' plans, on views that differ by a
    /// download or a processing state, changes nothing a reader may show. The generator reaches the second review's
    /// split at least 20 times by a download and 20 times by a processing state. A third source of groups,
    /// `trashGapGroup` (pklnx/dokumentum-legacy#388), reaches the trash-date gap: 20,000 groups, in at least 20 of which the rule without
    /// 4c's trash clause of the keepers' `instanceID` would make the entry leave the Trash sooner; and 20,000 groups
    /// with a sibling in instance 2 (B1 of the first review of pklnx/dokumentum-legacy#401), in at least 8 of which that happens while a
    /// sibling of the deleted row stays in the plan that deletes it (28 at seed 3883, 15 to 33 at twelve other seeds;
    /// a changed draw moves the count only within the threshold's bounds, as in `DedupeLegacyDateTests`).
    @Test func twoDevicesTogetherDoNotChangeWhatAReaderMayShow() {
        let result = Self.runTwoDeviceOracle(groups: 40_000)
        #expect(result.changing == 0, "\(result.changing) groups, first: \(result.first ?? "")")
        #expect(result.deleting > 5_000, "the devices delete in \(result.deleting) groups")
        #expect(result.splitDownloading >= 20, "a download reaches the split in \(result.splitDownloading) groups")
        #expect(result.splitProcessing >= 20, "a processing run reaches the split in \(result.splitProcessing) groups")
        let gap = Self.runTwoDeviceTrashGapOracle(groups: 20_000)
        #expect(gap.changing == 0, "\(gap.changing) gap groups, first: \(gap.first ?? "")")
        #expect(gap.deleting > 1_000, "the devices delete in \(gap.deleting) gap groups")
        #expect(
            gap.withoutTheTrashClause >= 20,
            "without the trash clause the entry leaves the Trash sooner in \(gap.withoutTheTrashClause) gap groups")
        let sibling = Self.runTwoDeviceTrashGapOracle(groups: 20_000, sibling: true)
        #expect(sibling.changing == 0, "\(sibling.changing) sibling gap groups, first: \(sibling.first ?? "")")
        #expect(
            sibling.siblingStays >= 8,
            "a sibling stays in the plan that deletes in \(sibling.siblingStays) sibling gap groups")
    }
}
