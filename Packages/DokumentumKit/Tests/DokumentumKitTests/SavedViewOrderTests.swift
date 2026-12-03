import DokumentumKit
import Foundation
import Testing

/// `SavedViewOrder` (pklnx/dokumentum-legacy#15, part 1 of pklnx/dokumentum-legacy#14/pklnx/dokumentum-legacy#15): the sidebar order of saved views, the same on every device, and the
/// numbers a new or moved view gets.
struct SavedViewOrderTests {
    typealias Entry = SavedViewOrder.Entry

    static let date = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func id(_ last: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012ld", last))!
    }

    static func entry(_ number: Int, _ sortOrder: Int, created: TimeInterval = 0) -> Entry {
        Entry(instanceID: id(number), sortOrder: sortOrder, createdAt: date.addingTimeInterval(created))
    }

    static func ids(_ entries: [Entry]) -> [Int] {
        entries.map { Int($0.instanceID.uuidString.suffix(12))! }
    }

    /// `entries` with `numbers` applied.
    static func applying(_ numbers: [UUID: Int], to entries: [Entry]) -> [Entry] {
        entries.map { entry in
            var entry = entry
            entry.sortOrder = numbers[entry.instanceID] ?? entry.sortOrder
            return entry
        }
    }

    /// By `sortOrder`, then `createdAt`, then `instanceID`, so equal numbers from two devices sort the same way
    /// whatever order the store returns them in.
    @Test func theOrderBreaksTiesByCreationThenInstanceID() {
        let entries = [
            Self.entry(5, 2_048), Self.entry(4, 1_024, created: 10), Self.entry(3, 1_024, created: 0),
            Self.entry(2, 1_024, created: 10), Self.entry(1, 3_072),
        ]
        #expect(Self.ids(SavedViewOrder.sorted(entries)) == [3, 2, 4, 5, 1])
        #expect(SavedViewOrder.sorted(entries.reversed()) == SavedViewOrder.sorted(entries))
        #expect(SavedViewOrder.sorted(entries.shuffled()) == SavedViewOrder.sorted(entries))
    }

    @Test func aNewViewIsAppendedAfterTheHighestNumber() {
        #expect(SavedViewOrder.gap == 1_024)
        #expect(SavedViewOrder.appended(after: []) == 1_024)
        #expect(SavedViewOrder.appended(after: [Self.entry(1, 5_000), Self.entry(2, 1_024)]) == 6_024)
    }

    /// A move into a gap writes the moved view only: the midpoint of its new neighbours, or a neighbour's number minus
    /// or plus `gap` at the start or the end.
    @Test func aMoveWritesTheMovedViewOnly() {
        let entries = [Self.entry(1, 1_024), Self.entry(2, 2_048), Self.entry(3, 3_072), Self.entry(4, 4_096)]
        #expect(SavedViewOrder.move(Self.id(4), to: 1, in: entries) == [Self.id(4): 1_536])
        #expect(SavedViewOrder.move(Self.id(1), to: 3, in: entries) == [Self.id(1): 5_120])
        #expect(SavedViewOrder.move(Self.id(3), to: 0, in: entries) == [Self.id(3): 0])
        #expect(SavedViewOrder.move(Self.id(1), to: 99, in: entries) == [Self.id(1): 5_120])
        #expect(SavedViewOrder.move(Self.id(4), to: -3, in: entries) == [Self.id(4): 0])
        for (moved, index, expected) in [(4, 1, [1, 4, 2, 3]), (1, 3, [2, 3, 4, 1]), (3, 0, [3, 1, 2, 4])] {
            let numbers = SavedViewOrder.move(Self.id(moved), to: index, in: entries)
            #expect(Self.ids(SavedViewOrder.sorted(Self.applying(numbers, to: entries))) == expected, "\(moved)")
        }
    }

    @Test func aMoveToItsOwnPlaceOrOfAnUnknownViewWritesNothing() {
        let entries = [Self.entry(1, 1_024), Self.entry(2, 2_048), Self.entry(3, 3_072)]
        #expect(SavedViewOrder.move(Self.id(2), to: 1, in: entries).isEmpty)
        #expect(SavedViewOrder.move(Self.id(9), to: 0, in: entries).isEmpty)
        #expect(SavedViewOrder.move(Self.id(1), to: 0, in: [Self.entry(1, 7)]).isEmpty)
    }

    /// With no integer left between the neighbours, every view gets a fresh number in steps of `gap`, in the new
    /// order; views whose number is already right are not written.
    @Test func noGapLeftRenumbersEveryViewAndKeepsTheOrder() {
        let entries = [Self.entry(1, 1_024), Self.entry(2, 1_025), Self.entry(3, 3_072)]
        let numbers = SavedViewOrder.move(Self.id(3), to: 1, in: entries)
        #expect(numbers == [Self.id(3): 2_048, Self.id(2): 3_072])
        let moved = Self.applying(numbers, to: entries)
        #expect(Self.ids(SavedViewOrder.sorted(moved)) == [1, 3, 2])
        #expect(SavedViewOrder.sorted(moved).map(\.sortOrder) == [1_024, 2_048, 3_072])

        // Equal numbers (two devices created views at once) have no gap between them either.
        let tied = [
            Self.entry(1, 1_024, created: 0), Self.entry(2, 1_024, created: 1), Self.entry(3, 1_024, created: 2),
        ]
        let renumbered = Self.applying(SavedViewOrder.move(Self.id(3), to: 1, in: tied), to: tied)
        #expect(Self.ids(SavedViewOrder.sorted(renumbered)) == [1, 3, 2])
        #expect(Set(renumbered.map(\.sortOrder)).count == 3)
    }

    /// Repeated moves into the same gap halve it until it is gone; about ten moves fit, then one renumbering, and the
    /// order the moves asked for holds throughout.
    @Test func repeatedMovesIntoOneGapEndInOneRenumbering() {
        var entries = [Self.entry(1, 1_024), Self.entry(2, 2_048)]
        var expected = [1, 2]
        var singleWrites = 0
        for number in 3...13 {
            entries.append(Self.entry(number, SavedViewOrder.appended(after: entries)))
            let numbers = SavedViewOrder.move(Self.id(number), to: 1, in: entries)
            if numbers.count == 1 { singleWrites += 1 }
            entries = Self.applying(numbers, to: entries)
            expected.insert(number, at: 1)
            #expect(Self.ids(SavedViewOrder.sorted(entries)) == expected, "move \(number)")
        }
        #expect(singleWrites == 10)
    }

    /// A synced number near `Int.max` or `Int.min` (another build, a damaged record) never traps (review B of pklnx/dokumentum-legacy#249,
    /// N1): an append past `Int.max` takes the highest number and sorts last by its later `createdAt`; a move between
    /// the extremes takes their midpoint; a move past either end renumbers.
    @Test func extremeNumbersNeverOverflow() {
        let high = Self.entry(1, Int.max - 10)
        let low = Self.entry(2, Int.min + 10)
        #expect(SavedViewOrder.appended(after: [high]) == Int.max - 10)
        #expect(SavedViewOrder.appended(after: [Self.entry(1, Int.max)]) == Int.max)
        let appended = Self.entry(3, SavedViewOrder.appended(after: [low, high]), created: 60)
        #expect(Self.ids(SavedViewOrder.sorted([low, high, appended])) == [2, 1, 3])

        // Between the two extremes: the true midpoint, one write.
        let middle = Self.entry(3, 0)
        let entries = [low, middle, high]
        #expect(SavedViewOrder.move(Self.id(3), to: 1, in: entries).isEmpty)
        let between = SavedViewOrder.move(Self.id(1), to: 1, in: [low, high, middle])
        #expect(between.count == 1)
        #expect(Self.ids(SavedViewOrder.sorted(Self.applying(between, to: [low, high, middle]))) == [2, 1, 3])
        let widest = [Self.entry(5, Int.min), Self.entry(6, Int.max), Self.entry(4, Int.max, created: 60)]
        #expect(SavedViewOrder.move(Self.id(4), to: 1, in: widest) == [Self.id(4): -1])

        // Past either end: renumbered, in the order the move asked for.
        for (moved, index, expected) in [(2, 2, [3, 1, 2]), (1, 0, [1, 2, 3])] {
            let numbers = SavedViewOrder.move(Self.id(moved), to: index, in: entries)
            #expect(numbers.count > 1, "\(moved)")
            #expect(Self.ids(SavedViewOrder.sorted(Self.applying(numbers, to: entries))) == expected, "\(moved)")
        }
    }

    /// `createdAt` breaks a tie at millisecond precision (pklnx/dokumentum-legacy#15, part 4; review B2 of pklnx/dokumentum-legacy#249): the CloudKit mirroring brings a
    /// date back cut to the millisecond while the creating device keeps the full value, so two views with equal numbers
    /// created within one millisecond must sort by `instanceID` on both devices.
    @Test func creationBreaksTiesAtMillisecondPrecision() {
        let created = Date(timeIntervalSince1970: 1_794_571_200.123_4)
        let cut = Date(timeIntervalSince1970: 1_794_571_200.123)
        // The creating device: view 2 a fraction of a millisecond before view 1, both with the full value.
        let here = [
            Entry(instanceID: Self.id(1), sortOrder: 1_024, createdAt: created.addingTimeInterval(0.000_3)),
            Entry(instanceID: Self.id(2), sortOrder: 1_024, createdAt: created),
        ]
        // The other device: both cut to the millisecond.
        let there = here.map { Entry(instanceID: $0.instanceID, sortOrder: $0.sortOrder, createdAt: cut) }
        #expect(Self.ids(SavedViewOrder.sorted(here)) == [1, 2])
        #expect(Self.ids(SavedViewOrder.sorted(there)) == [1, 2])
        // A whole millisecond apart, `createdAt` decides.
        let apart = [
            Entry(instanceID: Self.id(1), sortOrder: 1_024, createdAt: cut.addingTimeInterval(0.001)),
            Entry(instanceID: Self.id(2), sortOrder: 1_024, createdAt: cut),
        ]
        #expect(Self.ids(SavedViewOrder.sorted(apart)) == [2, 1])
        // A value a rounding error below a whole millisecond counts as that millisecond.
        #expect(SavedViewOrder.milliseconds(cut) == 1_794_571_200_123)
        #expect(SavedViewOrder.milliseconds(Date(timeIntervalSince1970: 1_794_571_200.122_999_9)) == 1_794_571_200_123)
        #expect(SavedViewOrder.milliseconds(Date(timeIntervalSince1970: 1_794_571_200.122_9)) == 1_794_571_200_122)
    }

    /// The one-microsecond tolerance (review A N3 of pklnx/dokumentum-legacy#253): at today's dates a `Double` holds about a quarter of a
    /// microsecond, so `…122.999_9` ms is already stored as `…123` and does not reach the tolerance. A value a quarter of
    /// a microsecond below a whole millisecond still counts as it; one more than a microsecond below does not.
    @Test func aValueWithinAMicrosecondBelowAMillisecondCountsAsIt() {
        let justBelow = Date(timeIntervalSince1970: 1_794_571_200.122_999_6)
        #expect(justBelow.timeIntervalSince1970 * 1_000 < 1_794_571_200_123)
        #expect(SavedViewOrder.milliseconds(justBelow) == 1_794_571_200_123)
        #expect(SavedViewOrder.milliseconds(Date(timeIntervalSince1970: 1_794_571_200.122_998_8)) == 1_794_571_200_122)
    }
}
