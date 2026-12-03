import DokumentumKit
import Foundation
import Testing

/// `CopyDates` (pklnx/dokumentum-legacy#339, part 1b-W of #32): whole milliseconds at the source, and the clock rule of a write.
struct CopyDatesTests {
    /// How a transfer can read a date back: the three readings of the plan (rounded to the nearest millisecond, and
    /// every date truncated, cutting the 1970 value or the reference-date value that `Date` stores).
    enum Reading: CaseIterable {
        case nearest, truncatedReferenceValue, truncatedUnixValue

        func apply(_ date: Date) -> Date {
            switch self {
            case .nearest:
                Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate * 1_000).rounded() / 1_000)
            case .truncatedReferenceValue:
                Date(
                    timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate * 1_000).rounded(.down)
                        / 1_000)
            case .truncatedUnixValue:
                Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1_000).rounded(.down) / 1_000)
            }
        }
    }

    /// Seeded dates over a few years, with every fraction of a millisecond.
    static let dates: [Date] = {
        var generator = SeededGenerator(seed: 339)
        return (0..<20_000).map { _ in
            Date(timeIntervalSince1970: 1_700_000_000 + Double.random(in: 0..<200_000_000, using: &generator))
        }
    }()

    /// The plain conversion, which the function must beat.
    static func plain(_ date: Date) -> Date {
        Date(timeIntervalSince1970: Double(SavedViewOrder.milliseconds(date)) / 1_000)
    }

    @Test func aWholeMillisecondDateIsStableAndKeepsItsMillisecond() {
        for date in Self.dates {
            let whole = CopyDates.wholeMilliseconds(date)
            #expect(SavedViewOrder.milliseconds(whole) == SavedViewOrder.milliseconds(date))
            #expect(CopyDates.wholeMilliseconds(whole) == whole)
            let milliseconds = whole.timeIntervalSince1970 * 1_000
            #expect(abs(milliseconds - milliseconds.rounded()) < 0.001)
        }
    }

    @Test func noSeededDateLosesAMillisecondUnderAnyReading() {
        var lost = 0
        for date in Self.dates {
            let whole = CopyDates.wholeMilliseconds(date)
            for reading in Reading.allCases
            where SavedViewOrder.milliseconds(reading.apply(whole)) != SavedViewOrder.milliseconds(whole) {
                lost += 1
            }
        }
        #expect(lost == 0)
    }

    /// The plain conversion is what the function replaces: it loses a millisecond when the reference-date value is
    /// truncated, for about a quarter of all dates. A pin that the readings above can fail.
    @Test func thePlainConversionLosesMillisecondsWhenTheReferenceValueIsTruncated() {
        let lost = Self.dates.filter {
            let plain = Self.plain($0)
            return SavedViewOrder.milliseconds(Reading.truncatedReferenceValue.apply(plain))
                != SavedViewOrder.milliseconds(plain)
        }.count
        #expect(lost > Self.dates.count / 10)
        #expect(lost < Self.dates.count / 2)
    }

    /// The result is at or above the millisecond in **exact** arithmetic (the review of pklnx/dokumentum-legacy#346, N1), also for dates before
    /// 2018, where the reference-date value has the finer step. In `Double` arithmetic the product of a value that lies
    /// below the millisecond by under 60 ns can round up to the millisecond: a check on that product misses 25 % of
    /// today's dates. `fma` has the exact sign of `seconds * 1000 - millisecond`.
    @Test func theDateIsNeverBelowItsMillisecondInExactArithmetic() {
        var generator = SeededGenerator(seed: 344)
        // 1990 to 2060, in whole milliseconds since 1970.
        let milliseconds = (0..<100_000).map { _ in
            Int64.random(in: 631_152_000_000..<2_871_000_000_000, using: &generator)
        }
        var below = 0
        var before2018 = 0
        for count in milliseconds {
            let date = CopyDates.date(milliseconds: count)
            let target = Double(count - 978_307_200_000)
            let sign = fma(date.timeIntervalSinceReferenceDate, 1_000, -target)
            if sign < 0 { below += 1 }
            if sign >= 1 { below += 1 }
            #expect(SavedViewOrder.milliseconds(date) == count)
            if date.timeIntervalSinceReferenceDate < 536_870_912 { before2018 += 1 }
        }
        #expect(below == 0, "dates below their millisecond, or a millisecond above it")
        #expect(before2018 > 1_000, "the sample holds dates before 2018")
    }

    @Test func theArchiveDateIsTheSameDate() throws {
        for date in Self.dates.prefix(2_000) {
            let whole = CopyDates.wholeMilliseconds(date)
            #expect(try #require(ArchiveDate.date(from: ArchiveDate.string(from: whole))) == whole)
            #expect(try #require(ArchiveDate.date(from: ArchiveDate.string(from: date))) == whole)
        }
    }

    @Test func extremeDatesNeitherTrapNorMoveTheMillisecond() {
        for date in [
            Date.distantPast, Date.distantFuture, Date(timeIntervalSince1970: -1.5), Date(timeIntervalSince1970: 0),
        ] {
            let whole = CopyDates.wholeMilliseconds(date)
            #expect(SavedViewOrder.milliseconds(whole) == SavedViewOrder.milliseconds(date))
        }
        _ = CopyDates.wholeMilliseconds(Date(timeIntervalSince1970: 1e30))
        _ = CopyDates.wholeMilliseconds(Date(timeIntervalSince1970: -1e30))
    }

    // MARK: The clock rule

    static let now = Date(timeIntervalSince1970: 1_794_571_200.123_4)

    @Test func withoutCopiesAndWithASaneClockTheDateIsTheWholeMillisecondOfNow() {
        let expected = CopyDates.wholeMilliseconds(Self.now)
        #expect(CopyDates.writeDate(now: Self.now, latestCopy: nil) == expected)
        // At least 1 ms after the latest copy: exactly now.
        let copy = Self.now.addingTimeInterval(-0.001_5)
        #expect(CopyDates.writeDate(now: Self.now, latestCopy: copy) == expected)
        #expect(CopyDates.writeDate(now: Self.now, latestCopy: Self.now.addingTimeInterval(-3_600)) == expected)
    }

    @Test func aLatestCopyAtOrAfterNowGivesItsMillisecondPlusOne() {
        let latest = Self.now.addingTimeInterval(120.000_7)
        let expected = SavedViewOrder.milliseconds(latest) + 1
        #expect(SavedViewOrder.milliseconds(CopyDates.writeDate(now: Self.now, latestCopy: latest)) == expected)
        // Equal dates, and the same millisecond: still plus 1 ms.
        #expect(
            SavedViewOrder.milliseconds(CopyDates.writeDate(now: Self.now, latestCopy: Self.now))
                == SavedViewOrder.milliseconds(Self.now) + 1)
        #expect(
            SavedViewOrder.milliseconds(
                CopyDates.writeDate(now: Self.now, latestCopy: Self.now.addingTimeInterval(0.000_3)))
                == SavedViewOrder.milliseconds(Self.now) + 1)
        // One millisecond ahead of now is still ahead by the rule: latest + 1 = now + 2.
        let ahead = Date(timeIntervalSince1970: Self.now.timeIntervalSince1970 + 0.001)
        #expect(
            SavedViewOrder.milliseconds(CopyDates.writeDate(now: Self.now, latestCopy: ahead))
                == SavedViewOrder.milliseconds(Self.now) + 2)
    }

    @Test func aDateBefore1970Works() {
        let before = Date(timeIntervalSince1970: -86_400.5)
        let result = CopyDates.writeDate(now: before.addingTimeInterval(-10), latestCopy: before)
        #expect(SavedViewOrder.milliseconds(result) == SavedViewOrder.milliseconds(before) + 1)
    }

    @Test func aDamagedDateNeverTraps() {
        let clamped = Date(timeIntervalSince1970: Double(Int64.max) / 1_000 * 4)
        let result = CopyDates.writeDate(now: Self.now, latestCopy: clamped)
        #expect(SavedViewOrder.milliseconds(result) == Int64.max)
        #expect(CopyDates.writeDate(now: clamped, latestCopy: clamped) == result)
        let low = Date(timeIntervalSince1970: -Double(Int64.max) / 1_000 * 4)
        #expect(CopyDates.writeDate(now: Self.now, latestCopy: low) == CopyDates.wholeMilliseconds(Self.now))
    }

    @Test func theResultOfARepeatedWriteMovesByOneMillisecondEachTime() {
        var latest = Self.now.addingTimeInterval(10)
        var last = SavedViewOrder.milliseconds(latest)
        for _ in 0..<5 {
            latest = CopyDates.writeDate(now: Self.now, latestCopy: latest)
            #expect(SavedViewOrder.milliseconds(latest) == last + 1)
            last += 1
        }
    }
}
