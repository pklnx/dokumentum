import DokumentumKit
import Foundation
import Testing

/// `CopyOrder` (pklnx/dokumentum-legacy#335, part 1a of #32): `precedes` for deletes and `pick` for readers. `pick` is called by the writers
/// and their checks through `DocumentCopies` (pklnx/dokumentum-legacy#339); `precedes` by nobody yet. These tests pin the functions themselves.
struct CopyOrderTests {
    typealias Copy = CopyOrder.Copy

    static func uuid(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))!
    }

    /// The whole seconds of the dates below, in milliseconds since 1970: the millisecond numbers of `dates` count from
    /// here.
    static let epoch: Int64 = 1_794_571_200_000

    /// A millisecond boundary: `epoch + 123` in `SavedViewOrder.milliseconds`.
    static let boundary: TimeInterval = 1_794_571_200.123

    /// Dates by the millisecond they count as (`SavedViewOrder.milliseconds`), several inside each one. Bucket 123
    /// holds the boundary itself, four values inside it and a value 0.4 µs below it, which still
    /// counts as 123 (the one-microsecond rule); bucket 122 holds a value 1.2 µs below it, which does not.
    static let dates: [(milliseconds: Int64, date: Date)] = {
        func entry(_ milliseconds: Int64, _ seconds: TimeInterval) -> (Int64, Date) {
            (milliseconds, Date(timeIntervalSince1970: seconds))
        }
        return [
            entry(122, 1_794_571_200.122_5), entry(122, 1_794_571_200.122_998_8), entry(123, 1_794_571_200.122_999_6),
            entry(123, boundary), entry(123, boundary + 0.000_1), entry(123, boundary + 0.000_3),
            entry(123, boundary + 0.000_5), entry(123, boundary + 0.000_7), entry(124, boundary + 0.001_2),
            entry(125, boundary + 0.002_4),
        ]
    }()

    /// The tokens, in `uuidString` order.
    static let tokens = (1...4).map { uuid(900 + $0) }

    static func copy(_ instance: Int, _ date: Date, _ token: UUID?) -> Copy {
        Copy(instanceID: uuid(instance), modifiedAt: date, tiebreaker: token)
    }

    static func copy(_ instance: Int, _ token: UUID?) -> Copy {
        copy(instance, Date(timeIntervalSince1970: boundary), token)
    }

    // MARK: precedes

    /// Test 1. Different `instanceID` orders by `instanceID` and nothing else; the same `instanceID` orders by token;
    /// a `nil` on either side, or equal tokens, is unordered in both directions.
    @Test func precedesOrdersByInstanceIDThenByToken() {
        let (t1, t2) = (Self.tokens[0], Self.tokens[1])
        let later = Date(timeIntervalSince1970: Self.boundary + 5)

        // Different instance: the instance decides, whatever the dates and tokens say.
        let low = Self.copy(1, later, t2)
        let high = Self.copy(2, Date(timeIntervalSince1970: Self.boundary), t1)
        #expect(CopyOrder.precedes(low, high))
        #expect(!CopyOrder.precedes(high, low))
        #expect(CopyOrder.precedes(Self.copy(1, nil), Self.copy(2, t1)))
        #expect(!CopyOrder.precedes(Self.copy(2, nil), Self.copy(1, t1)))

        // The same instance: the token decides, whatever the dates say.
        let first = Self.copy(7, later, t1)
        let second = Self.copy(7, Date(timeIntervalSince1970: Self.boundary), t2)
        #expect(CopyOrder.precedes(first, second))
        #expect(!CopyOrder.precedes(second, first))

        // Equal tokens, and a row compared with itself: unordered.
        let twin = Self.copy(7, later, t1)
        #expect(!CopyOrder.precedes(first, twin))
        #expect(!CopyOrder.precedes(twin, first))
        #expect(!CopyOrder.precedes(first, first))
    }

    /// Test 3. A row without a token is unordered against a row with one, in both directions, and against another
    /// row without one.
    @Test func aNilTokenIsUnorderedAgainstATokenAndAgainstNil() {
        let withToken = Self.copy(7, Self.tokens[0])
        let without = Self.copy(7, nil)
        #expect(!CopyOrder.precedes(withToken, without))
        #expect(!CopyOrder.precedes(without, withToken))
        #expect(!CopyOrder.precedes(without, Self.copy(7, nil)))
        // Not a strict weak ordering: `without` is unordered with both, though one of them precedes the other.
        let other = Self.copy(7, Self.tokens[1])
        #expect(CopyOrder.precedes(withToken, other))
        #expect(!CopyOrder.precedes(without, other) && !CopyOrder.precedes(other, without))
    }

    /// Test 2 (delta B1). No date is read: the same rows with their `modifiedAt` shuffled over dates at fractions .2,
    /// .7 and 1 µs below a millisecond boundary, one inside each millisecond and one a millisecond away, give the
    /// same answer for every pair. (`Copy` has no `createdAt`: the caller's row is mapped without it.)
    @Test func precedesReadsNoDate() {
        let fractions: [TimeInterval] = [0.000_2, 0.000_7, 0.000_999, 0.001_2, -0.000_001, -0.002]
        let dates = fractions.map { Date(timeIntervalSince1970: Self.boundary + $0) }
        let shape: [(instance: Int, token: UUID?)] = [
            (1, Self.tokens[0]), (1, Self.tokens[1]), (1, nil), (2, Self.tokens[0]), (2, nil), (3, nil),
            (1, Self.tokens[1]),
        ]
        func rows(_ dates: [Date]) -> [Copy] {
            shape.indices.map { Self.copy(shape[$0].instance, dates[$0 % dates.count], shape[$0].token) }
        }
        func answers(_ rows: [Copy]) -> [Bool] {
            rows.flatMap { a in rows.map { b in CopyOrder.precedes(a, b) } }
        }
        let baseline = answers(rows([dates[0]]))
        var generator = SeededGenerator(seed: 335)
        for _ in 0..<200 {
            #expect(answers(rows(dates.shuffled(using: &generator))) == baseline)
        }
        // The baseline itself is not trivial: some pairs are ordered, some are not.
        #expect(baseline.contains(true) && baseline.contains(false))
    }

    // MARK: pick

    @Test func theTableOfDatesHoldsTheMillisecondsItNames() {
        for (milliseconds, date) in Self.dates {
            #expect(SavedViewOrder.milliseconds(date) - Self.epoch == milliseconds, "\(date.timeIntervalSince1970)")
        }
    }

    @Test func pickChoosesByModificationThenTokenThenFetchOrder() {
        let at = { (offset: TimeInterval) in Date(timeIntervalSince1970: Self.boundary + offset) }
        let (t1, t2) = (Self.tokens[0], Self.tokens[1])
        #expect(CopyOrder.pick([]) == nil)
        #expect(CopyOrder.pick([Self.copy(1, at(0), nil)]) == 0)
        // The later modification wins against a smaller token, and against a token at all.
        #expect(CopyOrder.pick([Self.copy(1, at(0), t1), Self.copy(1, at(0.002), t2)]) == 1)
        #expect(CopyOrder.pick([Self.copy(1, at(0), t1), Self.copy(1, at(0.002), nil)]) == 1)
        // Equal in milliseconds: a token before none, then the smaller token.
        #expect(CopyOrder.pick([Self.copy(1, at(0), nil), Self.copy(1, at(0.000_4), t2)]) == 1)
        #expect(CopyOrder.pick([Self.copy(1, at(0), t2), Self.copy(1, at(0.000_4), t1)]) == 1)
        #expect(CopyOrder.pick([Self.copy(1, at(0), t1), Self.copy(1, at(0.000_4), t2)]) == 0)
        // Equal tokens, or none at all, are a tie: the first in fetch order.
        #expect(CopyOrder.pick([Self.copy(1, at(0.000_4), t1), Self.copy(1, at(0), t1)]) == 0)
        #expect(CopyOrder.pick([Self.copy(1, at(0.000_4), nil), Self.copy(1, at(0), nil)]) == 0)
        #expect(CopyOrder.pick([Self.copy(1, at(0), nil), Self.copy(1, at(0.000_4), nil)]) == 0)
        // A value 0.4 µs below the boundary counts as the boundary, so the token decides, not the
        // date; 1.2 µs below it is the millisecond before.
        let justBelow = Date(timeIntervalSince1970: 1_794_571_200.122_999_6)
        let wellBelow = Date(timeIntervalSince1970: 1_794_571_200.122_998_8)
        #expect(CopyOrder.pick([Self.copy(1, at(0), t2), Self.copy(1, justBelow, t1)]) == 1)
        #expect(CopyOrder.pick([Self.copy(1, at(0), t2), Self.copy(1, wellBelow, t1)]) == 0)
    }

    private struct Row {
        var copy: Copy
        var milliseconds: Int64
    }

    /// The oracle, written from the rule and the intended millisecond of each row, not from `SavedViewOrder`: among the
    /// rows with the greatest millisecond, the ones with a token if any have one, the smallest token among them, and of
    /// those the first in fetch order.
    private static func expectedPick(_ rows: [Row]) -> Int? {
        guard let newest = rows.map(\.milliseconds).max() else { return nil }
        var candidates = rows.indices.filter { rows[$0].milliseconds == newest }
        if candidates.contains(where: { rows[$0].copy.tiebreaker != nil }) {
            candidates.removeAll { rows[$0].copy.tiebreaker == nil }
            let smallest = candidates.compactMap { rows[$0].copy.tiebreaker?.uuidString }.min()
            candidates.removeAll { rows[$0].copy.tiebreaker?.uuidString != smallest }
        }
        return candidates.first
    }

    /// **The generator (N8)** draws its rows from `dates`, so several rows sit inside one millisecond, and the boundary
    /// and a value 0.4 µs below it side by side. Half the groups give a token that grows with the
    /// date, so inside the newest millisecond the smaller token sits on the earlier date: `pick` must take it, where a
    /// raw `Date` takes the later one. A third of the groups stay inside one millisecond altogether.
    private static func group(_ generator: inout SeededGenerator) -> [Row] {
        let count = Int.random(in: 1...6, using: &generator)
        let oneMillisecond = Int.random(in: 0..<3, using: &generator) == 0
        let growing = Bool.random(using: &generator)
        let candidates = dates.indices.filter { !oneMillisecond || dates[$0].milliseconds == 123 }
        return (0..<count).map { _ in
            let index = candidates.randomElement(using: &generator) ?? 0
            let withToken = Int.random(in: 0..<4, using: &generator) != 0
            let token = tokens[
                growing ? min(index / 3, tokens.count - 1) : Int.random(in: 0..<tokens.count, using: &generator)]
            return Row(
                copy: copy(1, dates[index].date, withToken ? token : nil), milliseconds: dates[index].milliseconds)
        }
    }

    /// Test 4. Over random groups of up to six rows, `pick` is the oracle's row; and where every row is in one
    /// millisecond, it is a minimal row of `precedes` (one with a token whenever any row has one).
    @Test func pickMatchesTheRuleOverRandomGroups() {
        var generator = SeededGenerator(seed: 281)
        var sawOneMillisecond = 0
        var sawEqualTokens = 0
        for _ in 0..<3_000 {
            let rows = Self.group(&generator)
            let picked = CopyOrder.pick(rows.map(\.copy))
            #expect(picked == Self.expectedPick(rows), "\(rows.map { ($0.milliseconds, $0.copy.tiebreaker) })")
            guard let picked else { continue }
            if Set(rows.map(\.milliseconds)).count == 1 {
                sawOneMillisecond += 1
                for other in rows { #expect(!CopyOrder.precedes(other.copy, rows[picked].copy)) }
                if rows.contains(where: { $0.copy.tiebreaker != nil }) {
                    #expect(rows[picked].copy.tiebreaker != nil)
                }
            }
            let tied = rows.filter {
                $0.milliseconds == rows[picked].milliseconds && $0.copy.tiebreaker == rows[picked].copy.tiebreaker
            }
            if rows[picked].copy.tiebreaker != nil, tied.count > 1 { sawEqualTokens += 1 }
        }
        // The generator reaches the cases the assertions are about.
        #expect(sawOneMillisecond > 300)
        #expect(sawEqualTokens > 50)
    }

    /// The pick does not depend on the fetch order, except for ties that cannot be told apart by anything but the
    /// place: a group in which no two rows are equal in millisecond and token, shuffled, gives the same row.
    @Test func pickOfRowsWithoutTiesIgnoresTheFetchOrder() {
        var generator = SeededGenerator(seed: 1_024)
        var checked = 0
        for _ in 0..<1_000 {
            let rows = Self.group(&generator)
            let keys = rows.map { "\($0.milliseconds) \($0.copy.tiebreaker?.uuidString ?? "-")" }
            guard Set(keys).count == rows.count else { continue }
            checked += 1
            let expected = CopyOrder.pick(rows.map(\.copy)).map { rows[$0].copy }
            let shuffled = rows.shuffled(using: &generator).map(\.copy)
            #expect(CopyOrder.pick(shuffled).map { shuffled[$0] } == expected)
        }
        #expect(checked > 100)
    }
}

/// `CopyOrder.uniquePick` (pklnx/dokumentum-legacy#331, test 1): the pick when no other copy ties with it, `nil` for a tied top, the same
/// row for every order of the input. Metadata copies pass one constant date, so the token alone decides.
struct CopyOrderUniquePickTests {
    typealias Copy = CopyOrder.Copy

    static let date = Date(timeIntervalSinceReferenceDate: 0)

    static func copy(_ token: UUID?) -> Copy {
        Copy(instanceID: CopyOrderTests.uuid(1), modifiedAt: date, tiebreaker: token)
    }

    /// A unique smallest token gives its index; two `nil` tokens, equal tokens, or an empty list give `nil`; a token
    /// against `nil` gives the token's row; and a tie below the top does not matter (counter-proof: returning `pick`
    /// unconditionally fails the tie cases).
    @Test func uniquePickNamesTheUniqueTopOnly() {
        let (t1, t2) = (CopyOrderTests.tokens[0], CopyOrderTests.tokens[1])
        #expect(CopyOrder.uniquePick([Self.copy(t2), Self.copy(t1)]) == 1)
        #expect(CopyOrder.uniquePick([Self.copy(t1), Self.copy(t2)]) == 0)
        #expect(CopyOrder.uniquePick([Self.copy(nil), Self.copy(nil)]) == nil)
        #expect(CopyOrder.uniquePick([Self.copy(t1), Self.copy(t1)]) == nil)
        #expect(CopyOrder.uniquePick([Self.copy(t2), Self.copy(t1), Self.copy(t1)]) == nil)
        #expect(CopyOrder.uniquePick([Self.copy(nil), Self.copy(t2)]) == 1)
        #expect(CopyOrder.uniquePick([Self.copy(t2), Self.copy(nil)]) == 0)
        #expect(CopyOrder.uniquePick([Self.copy(t1), Self.copy(nil), Self.copy(nil)]) == 0)
        #expect(CopyOrder.uniquePick([Self.copy(t1), Self.copy(t2), Self.copy(t2)]) == 0)
        #expect(CopyOrder.uniquePick([Self.copy(nil)]) == 0)
        #expect(CopyOrder.uniquePick([]) == nil)
    }

    /// For every permutation of groups of up to four copies, with tokens drawn from two values and `nil`, the unique
    /// pick names the same row (the same token) or `nil` in every order, and it is `nil` exactly when the smallest
    /// token (or, without tokens, `nil`) appears more than once (counter-proof: returning `pick` unconditionally fails
    /// the `nil` cases).
    @Test func uniquePickIsTheSameForEveryOrder() {
        let values: [UUID?] = [nil, CopyOrderTests.tokens[0], CopyOrderTests.tokens[1]]
        var groups: [[UUID?]] = [[]]
        for _ in 1...4 { groups += groups.filter { $0.count < 4 }.flatMap { group in values.map { group + [$0] } } }
        var sawTied = 0
        var sawUnique = 0
        for group in Set(groups.filter { !$0.isEmpty }.map { $0.map(\.?.uuidString) }) {
            let tokens = group.map { $0.flatMap(UUID.init(uuidString:)) }
            let present = tokens.compactMap { $0 }.map(\.uuidString)
            let top: String? = present.min()
            let count = tokens.filter { $0?.uuidString == top }.count
            let expected: String?? = count > 1 ? .none : .some(top)
            for order in Self.permutations(tokens) {
                let picked = CopyOrder.uniquePick(order.map(Self.copy))
                let token: String?? = picked.map { order[$0]?.uuidString }
                #expect(token == expected, "\(order)")
            }
            if count > 1 { sawTied += 1 } else { sawUnique += 1 }
        }
        #expect(sawTied > 10 && sawUnique > 10)
    }

    static func permutations<T>(_ items: [T]) -> [[T]] {
        guard items.count > 1 else { return [items] }
        return items.indices.flatMap { index in
            var rest = items
            let item = rest.remove(at: index)
            return permutations(rest).map { [item] + $0 }
        }
    }
}
