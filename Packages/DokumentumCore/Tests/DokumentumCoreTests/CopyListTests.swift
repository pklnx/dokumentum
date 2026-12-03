import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The list and the Spotlight reader collapse copies the same way (pklnx/dokumentum-legacy#344, part 1b-R of #32; tests 4, 5 and 9b): one row
/// per `instanceID`, the pick, at the position the pick's dates give, with the pick's `modifiedAt`.
struct CopyListTests {
    static let start = processingStart

    private static func shown(_ id: UUID, in container: ModelContainer) throws -> LibraryDocument? {
        try StoreLibrarySource.read(in: ModelContext(container)).documents.first { $0.instanceID == id }
    }

    // MARK: Test 4, the collapse

    /// The list shows one row per `instanceID`, the pick's, trashed or not; rows that share only an `id` all stay.
    @Test func theListShowsOneRowPerInstanceID() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let copies = try TestSupport.insertCopies(
            [
                CopySpec("Older", token: copyToken(2), modifiedAt: Self.start),
                CopySpec("Pick", token: copyToken(1), modifiedAt: Self.start.addingTimeInterval(5)),
                CopySpec("Third", token: copyToken(3), modifiedAt: Self.start.addingTimeInterval(2)),
            ], into: store.container)
        // Two documents that share only the `id`: until part 3 deletes one, both are listed.
        let sharedID = UUID()
        let first = try TestSupport.insertCopies([CopySpec("Same id 1")], into: store.container, id: sharedID)
        let second = try TestSupport.insertCopies([CopySpec("Same id 2")], into: store.container, id: sharedID)

        let rows = try StoreLibrarySource.read(in: ModelContext(store.container)).documents
        #expect(rows.count == 3)
        #expect(rows.filter { $0.instanceID == copies }.map(\.title) == ["Pick"])
        #expect(Set(rows.map(\.instanceID)) == [copies, first, second])
    }

    /// The Spotlight reader collapses before the mapping, so each item holds the `modifiedAt` of **its own** pick
    /// (delta B7): the mapping stays one to one. Two documents with copies, whose summaries interleave. *Counter-proof:*
    /// collapsing inside `LibraryMapping.snapshot` shifts the pairs, and an item gets another document's `modifiedAt`.
    @Test func eachItemHoldsTheModifiedAtOfItsOwnPick() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        func at(_ seconds: Double) -> Date { Self.start.addingTimeInterval(seconds) }
        // `createdAt` orders the list: B's rows come first, then A's, and each pair is split by the other document's.
        let a = try TestSupport.insertCopies(
            [
                CopySpec("A old", token: copyToken(1), modifiedAt: at(10), createdAt: at(10)),
                CopySpec("A pick", token: copyToken(2), modifiedAt: at(40), createdAt: at(30)),
            ], into: store.container)
        let b = try TestSupport.insertCopies(
            [
                CopySpec("B pick", token: copyToken(1), modifiedAt: at(50), createdAt: at(20)),
                CopySpec("B old", token: copyToken(2), modifiedAt: at(20), createdAt: at(40)),
            ], into: store.container)

        let documents = try SpotlightStoreReader.documents(in: ModelContext(store.container))

        #expect(documents.count == 2)
        #expect(documents[a]?.title == "A pick" && documents[a]?.modifiedAt == at(40))
        #expect(documents[b]?.title == "B pick" && documents[b]?.modifiedAt == at(50))
    }

    /// A document keeps the list position of its pick: the two copies have different `documentDate`, and the row
    /// stands where the **pick's** date puts it. *Counter-proof:* keeping the other copy's row puts it elsewhere.
    @Test func aDocumentKeepsTheListPositionOfItsPick() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        func day(_ number: Double) -> Date { Self.start.addingTimeInterval(number * 86_400) }
        let newest = try TestSupport.insertCopies(
            [CopySpec("Newest").with { $0.documentDate = day(30) }], into: store.container)
        let middle = try TestSupport.insertCopies(
            [CopySpec("Middle").with { $0.documentDate = day(20) }], into: store.container)
        let oldest = try TestSupport.insertCopies(
            [CopySpec("Oldest").with { $0.documentDate = day(10) }], into: store.container)
        // The pick's date puts the document between "Newest" and "Middle"; the other copy's would put it first.
        let copies = try TestSupport.insertCopies(
            [
                CopySpec("Other", token: copyToken(1), modifiedAt: Self.start).with { $0.documentDate = day(40) },
                CopySpec("Pick", token: copyToken(2), modifiedAt: Self.start.addingTimeInterval(5)).with {
                    $0.documentDate = day(25)
                },
            ], into: store.container)

        let rows = try StoreLibrarySource.read(in: ModelContext(store.container)).documents

        #expect(rows.map(\.instanceID) == [newest, copies, middle, oldest])
        #expect(rows.map(\.title) == ["Newest", "Pick", "Middle", "Oldest"])
    }

    // MARK: Test 5, the edited copy is shown

    /// How a transfer can read a date back (as `CopyDatesTests`): to the nearest millisecond, or truncated, cutting the
    /// 1970 value or the reference-date value that `Date` stores.
    enum Reading: CaseIterable, CustomStringConvertible {
        case unchanged, nearest, truncatedReferenceValue, truncatedUnixValue

        var description: String {
            switch self {
            case .unchanged: "unchanged"
            case .nearest: "nearest"
            case .truncatedReferenceValue: "truncatedReferenceValue"
            case .truncatedUnixValue: "truncatedUnixValue"
            }
        }

        func apply(_ date: Date) -> Date {
            switch self {
            case .unchanged:
                date
            case .nearest:
                Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate * 1_000).rounded() / 1_000)
            case .truncatedReferenceValue:
                Date(
                    timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate * 1_000).rounded(.down) / 1_000
                )
            case .truncatedUnixValue:
                Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1_000).rounded(.down) / 1_000)
            }
        }
    }

    /// For rows written by this build (whole-millisecond dates) the edited copy is shown on both devices when its
    /// `modifiedAt` is later by **1 ms or more**, whichever way the transfer reads the dates, and whichever copy has the
    /// smaller token or was inserted first (delta B8, N2, N5): no residual. *Counter-proof:* the token first (the order
    /// of `CopyOrder.pick` turned round) shows the other copy for the copy with the larger token.
    @Test(arguments: Reading.allCases, [true, false])
    func theEditedCopyIsShownOnBothDevices(reading: Reading, editedHasTheSmallerToken: Bool) throws {
        // Whole milliseconds, as a write of this build stores them (`CopyDates`).
        let base = CopyDates.wholeMilliseconds(Date(timeIntervalSince1970: 1_794_571_200.123_456))
        for milliseconds in [Int64(1), 2, 1_000] {
            let store = try ProcessingStore()
            defer { store.remove() }
            let edited = CopyDates.date(milliseconds: SavedViewOrder.milliseconds(base) + milliseconds)
            let (editedToken, otherToken) = editedHasTheSmallerToken ? (1, 2) : (2, 1)
            let id = try TestSupport.insertCopies(
                [
                    CopySpec("Other", token: copyToken(otherToken), modifiedAt: reading.apply(base)),
                    CopySpec("Edited", token: copyToken(editedToken), modifiedAt: reading.apply(edited)),
                ], into: store.container)

            #expect(try Self.shown(id, in: store.container)?.title == "Edited", "\(milliseconds) ms later")
        }
    }

    /// The **legacy** residual (6): an original with a sub-millisecond `modifiedAt` and an importer copy of it (the
    /// archive's whole-millisecond value) are picked by the token on the device that holds the exact date, and by the
    /// date on a device that reads it rounded to the nearest millisecond, for about half of all dates. The two devices
    /// then show different copies in about a quarter of such pairs (24.9 % simulated on the plan review). Only rows
    /// written before the whole-millisecond rule have it. This is the only place that still shows it.
    @Test func aLegacyPairCanBePickedDifferentlyOnTwoDevices() {
        var generator = SeededGenerator(seed: 344)
        let pairs = 20_000
        let instanceID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
        var differing: [Reading: [Bool: Int]] = [:]
        for _ in 0..<pairs {
            let original = Date(
                timeIntervalSince1970: 1_794_000_000 + Double.random(in: 0..<10_000_000, using: &generator))
            let importer = CopyDates.wholeMilliseconds(original)
            for originalHasTheSmallerToken in [true, false] {
                let tokens = originalHasTheSmallerToken ? (copyToken(1), copyToken(2)) : (copyToken(2), copyToken(1))
                func pick(_ originalDate: Date) -> Int? {
                    CopyOrder.pick([
                        CopyOrder.Copy(instanceID: instanceID, modifiedAt: originalDate, tiebreaker: tokens.0),
                        CopyOrder.Copy(instanceID: instanceID, modifiedAt: importer, tiebreaker: tokens.1),
                    ])
                }
                // One device holds the exact date, the other reads it as `reading` says.
                for reading in Reading.allCases where pick(original) != pick(reading.apply(original)) {
                    differing[reading, default: [:]][originalHasTheSmallerToken, default: 0] += 1
                }
            }
        }
        func rate(_ reading: Reading, originalHasTheSmallerToken: Bool? = nil) -> Double {
            let counts = differing[reading] ?? [:]
            guard let originalHasTheSmallerToken else {
                return Double(counts.values.reduce(0, +)) / Double(pairs * 2)
            }
            return Double(counts[originalHasTheSmallerToken] ?? 0) / Double(pairs)
        }
        // Reading to the nearest millisecond: the exact device picks by the token (the copy ties on the millisecond); the
        // rounded one picks the original by its date when the rounding went up. They differ only where the token names the
        // importer copy, for half of the dates: a quarter of all pairs (the stated 24.9 %; 24.995 % measured).
        #expect(rate(.unchanged) == 0)
        #expect(rate(.nearest, originalHasTheSmallerToken: true) == 0, "the original has the smaller token: same pick")
        let copySmaller = rate(.nearest, originalHasTheSmallerToken: false)
        #expect(copySmaller > 0.47 && copySmaller < 0.53, "\(copySmaller)")
        #expect(rate(.nearest) > 0.23 && rate(.nearest) < 0.27, "\(rate(.nearest))")
        // The other direction, much rarer: a transfer that truncates can lose a millisecond of the original (the
        // one-microsecond rule of `CopyOrder.pick` absorbs most), and then the importer copy wins where the original has the
        // smaller token (measured 0.16 % of those pairs).
        for reading in [Reading.truncatedReferenceValue, .truncatedUnixValue] {
            #expect(rate(reading, originalHasTheSmallerToken: false) == 0)
            #expect(rate(reading, originalHasTheSmallerToken: true) > 0, "\(reading)")
            #expect(rate(reading) < 0.01, "\(reading): \(rate(reading))")
        }
    }

    // MARK: Test 9b, mixed trash, the list side

    private static func mixedTrash() -> [CopySpec] {
        [
            CopySpec("Live", token: copyToken(1), modifiedAt: purgeStart, createdAt: purgeStart),
            CopySpec(
                "Trashed pick", token: copyToken(2), modifiedAt: purgeStart.addingTimeInterval(100),
                createdAt: purgeStart.addingTimeInterval(1)
            ).with { $0.deletedAt = purgeStart },
        ]
    }

    /// A trashed pick hides a live copy: the list shows the document, once, in the Trash. **The live copy has the smaller
    /// token and an earlier `modifiedAt`** (N9). When the purge deletes the pick, the document is back, live.
    /// *Counter-proof:* the pick ignoring `modifiedAt` shows the live copy from the start.
    @Test func aTrashedPickHidesTheLiveCopyUntilThePurgeDeletesIt() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies(Self.mixedTrash(), into: store.container)
        let before = try #require(try Self.shown(id, in: store.container))
        #expect(before.title == "Trashed pick" && before.isTrashed, "the list shows it in the Trash only")
        let rows = try StoreLibrarySource.read(in: ModelContext(store.container)).documents
        #expect(rows.filter { $0.instanceID == id }.count == 1)
        try store.see(at: purgeStart)

        #expect(try store.perform().deleted == 1)

        let after = try #require(try Self.shown(id, in: store.container))
        #expect(after.title == "Live" && !after.isTrashed, "the document is back, live")
    }

    /// The same with **Empty Trash** in place of the purge, on a trashed pick that has not expired: the live copy is back
    /// in the library at once. *Counter-proof:* the pick ignoring `modifiedAt`.
    @MainActor
    @Test func aTrashedPickHidesTheLiveCopyUntilEmptyTrashDeletesIt() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        var specs = Self.mixedTrash()
        let now = purgeStart.addingTimeInterval(86_400)
        specs[1].deletedAt = now.addingTimeInterval(-3_600)
        let id = try TestSupport.insertCopies(specs, into: store.container)
        let before = try #require(try Self.shown(id, in: store.container))
        #expect(before.title == "Trashed pick" && before.isTrashed)

        let deleted = try DocumentTrash(context: store.container.mainContext, now: { now }).emptyTrash(confirmed: [id])

        #expect(deleted == [id])
        let after = try #require(try Self.shown(id, in: store.container))
        #expect(after.title == "Live" && !after.isTrashed)
    }
}
