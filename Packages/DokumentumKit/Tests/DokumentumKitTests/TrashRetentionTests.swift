import DokumentumKit
import Foundation
import Testing

/// The Trash's retention rule (pklnx/dokumentum-legacy#16, part 1a): expiry on the local day `day(deletedAt) + 30`, "days left" clamped to
/// 1–30, the daylight-saving changes and a time-zone change, and the interval form part 1b's Debug override drives.
struct TrashRetentionTests {
    static let rule = TrashRetention.standard

    static func zone(_ identifier: String) throws -> TimeZone {
        try #require(TimeZone(identifier: identifier))
    }

    static func day(_ year: Int, _ month: Int, _ day: Int) throws -> DeadlineDay {
        try #require(DeadlineDay(year: year, month: month, day: day))
    }

    /// The instant of a wall-clock time in `timeZone`.
    static func instant(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, in timeZone: TimeZone
    ) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        return try #require(calendar.date(from: components))
    }

    /// The moment at `today` in `timeZone`; the day form never looks at `now`.
    static func at(_ today: DeadlineDay, in timeZone: TimeZone, now: Date = .distantPast) -> TrashRetention.Moment {
        TrashRetention.Moment(now: now, today: today, timeZone: timeZone)
    }

    @Test func theRuleIsThirtyCalendarDaysWithASevenDayGrace() {
        #expect(TrashRetention.standard == TrashRetention(.days(30)))
        #expect(TrashRetention.days == 30)
        #expect(TrashRetention.graceDays == 7)
        #expect(TrashRetention.importGateMargin == 3_600)
        #expect(TrashRetention.purgeBatchSize == 50)
    }

    /// 30 days left on the day of the move, 1 on the last day, expired on day 30.
    @Test func theDaysLeftCountDownAndTheDocumentExpiresOnDayThirty() throws {
        let berlin = try Self.zone("Europe/Berlin")
        let deletedAt = try Self.instant(2026, 11, 7, 10, 0, in: berlin)
        #expect(Self.rule.expiryDay(deletedAt: deletedAt, timeZone: berlin) == (try Self.day(2026, 12, 7)))

        let cases: [(DeadlineDay, Int?)] = [
            (try Self.day(2026, 11, 7), 30),
            (try Self.day(2026, 11, 8), 29),
            (try Self.day(2026, 12, 6), 1),
            (try Self.day(2026, 12, 7), nil),
            (try Self.day(2027, 3, 1), nil),
        ]
        for (today, left) in cases {
            let moment = Self.at(today, in: berlin)
            #expect(Self.rule.daysLeft(deletedAt: deletedAt, at: moment) == left, "\(today)")
            #expect(Self.rule.isExpired(deletedAt: deletedAt, at: moment) == (left == nil), "\(today)")
        }
    }

    /// The day of the move counts, not the hour: a minute before and a minute after midnight are a day apart.
    @Test func theLocalDayOfTheMoveCounts() throws {
        let berlin = try Self.zone("Europe/Berlin")
        let beforeMidnight = try Self.instant(2026, 11, 7, 23, 59, in: berlin)
        let afterMidnight = try Self.instant(2026, 11, 8, 0, 1, in: berlin)
        let today = Self.at(try Self.day(2026, 12, 7), in: berlin)
        #expect(Self.rule.isExpired(deletedAt: beforeMidnight, at: today))
        #expect(!Self.rule.isExpired(deletedAt: afterMidnight, at: today))
        #expect(Self.rule.daysLeft(deletedAt: afterMidnight, at: today) == 1)
    }

    /// Berlin's spring change (29 March 2026, one hour less): moved at 23:30 on 28 March, the document expires on
    /// 27 April. 30 × 24 hours later it would be 00:30 on 28 April.
    @Test func theSpringChangeDoesNotMoveTheExpiry() throws {
        let berlin = try Self.zone("Europe/Berlin")
        let deletedAt = try Self.instant(2026, 3, 28, 23, 30, in: berlin)
        #expect(Self.rule.expiryDay(deletedAt: deletedAt, timeZone: berlin) == (try Self.day(2026, 4, 27)))
        #expect(Self.rule.daysLeft(deletedAt: deletedAt, at: Self.at(try Self.day(2026, 4, 26), in: berlin)) == 1)
        #expect(Self.rule.isExpired(deletedAt: deletedAt, at: Self.at(try Self.day(2026, 4, 27), in: berlin)))
    }

    /// Berlin's autumn change (25 October 2026, one hour more): moved at 00:30 on 10 October, the document expires on
    /// 9 November and has a day left on 8 November. 30 × 24 hours later it would be 23:30 on 8 November.
    @Test func theAutumnChangeDoesNotMoveTheExpiry() throws {
        let berlin = try Self.zone("Europe/Berlin")
        let deletedAt = try Self.instant(2026, 10, 10, 0, 30, in: berlin)
        #expect(Self.rule.expiryDay(deletedAt: deletedAt, timeZone: berlin) == (try Self.day(2026, 11, 9)))
        let lastDay = Self.at(try Self.day(2026, 11, 8), in: berlin)
        #expect(!Self.rule.isExpired(deletedAt: deletedAt, at: lastDay))
        #expect(Self.rule.daysLeft(deletedAt: deletedAt, at: lastDay) == 1)
        #expect(Self.rule.isExpired(deletedAt: deletedAt, at: Self.at(try Self.day(2026, 11, 9), in: berlin)))
    }

    /// Each device reads `deletedAt` in its current time zone: 23:30 in Berlin is the next morning in Tokyo, so after
    /// a move to Tokyo the document keeps one more day.
    @Test func aTimeZoneChangeReadsTheMoveInTheNewZone() throws {
        let berlin = try Self.zone("Europe/Berlin")
        let tokyo = try Self.zone("Asia/Tokyo")
        let deletedAt = try Self.instant(2026, 11, 7, 23, 30, in: berlin)
        let today = try Self.day(2026, 12, 7)
        #expect(Self.rule.isExpired(deletedAt: deletedAt, at: Self.at(today, in: berlin)))
        #expect(Self.rule.expiryDay(deletedAt: deletedAt, timeZone: tokyo) == (try Self.day(2026, 12, 8)))
        #expect(Self.rule.daysLeft(deletedAt: deletedAt, at: Self.at(today, in: tokyo)) == 1)
    }

    /// A `deletedAt` in the future (the trashing device's clock runs ahead) shows 30 days, never more (N1).
    @Test func aFutureMoveShowsThirtyDaysNeverMore() throws {
        let berlin = try Self.zone("Europe/Berlin")
        let deletedAt = try Self.instant(2027, 1, 31, 12, 0, in: berlin)
        let today = Self.at(try Self.day(2026, 11, 15), in: berlin)
        #expect(Self.rule.daysLeft(deletedAt: deletedAt, at: today) == 30)
        #expect(!Self.rule.isExpired(deletedAt: deletedAt, at: today))
    }

    /// A clock outside the years 1000–9999 reads as the first or the last day there is: a move "in the year 500" has
    /// expired, one at the end of time has not.
    @Test func aMoveOutsideTheYearsReadsAsTheFirstOrLastDay() throws {
        let utc = try Self.zone("UTC")
        let today = Self.at(try Self.day(2026, 11, 15), in: utc)
        let longAgo = Date(timeIntervalSince1970: -50_000_000_000)
        #expect(DeadlineDay.today(in: utc, now: longAgo) == nil)
        #expect(Self.rule.isExpired(deletedAt: longAgo, at: today))
        #expect(!Self.rule.isExpired(deletedAt: .distantFuture, at: today))
        #expect(Self.rule.daysLeft(deletedAt: .distantFuture, at: today) == 30)
    }

    /// The interval form (part 1b's `-TrashRetentionMinutes`) compares instants and ignores the day, and the day form
    /// ignores the instant: a fixed `-UITestToday` decides it alone.
    @Test func theIntervalFormComparesInstantsAndTheDayFormDays() throws {
        let berlin = try Self.zone("Europe/Berlin")
        let deletedAt = try Self.instant(2026, 11, 7, 10, 0, in: berlin)
        let twoMinutes = TrashRetention(.interval(120))
        let sameDay = try Self.day(2026, 11, 7)
        let laterDay = try Self.day(2027, 1, 1)
        #expect(twoMinutes.expiryDay(deletedAt: deletedAt, timeZone: berlin) == nil)

        let before = Self.at(laterDay, in: berlin, now: deletedAt.addingTimeInterval(119))
        #expect(!twoMinutes.isExpired(deletedAt: deletedAt, at: before), "a later day does not expire it")
        #expect(twoMinutes.daysLeft(deletedAt: deletedAt, at: before) == 1)
        let after = Self.at(sameDay, in: berlin, now: deletedAt.addingTimeInterval(120))
        #expect(twoMinutes.isExpired(deletedAt: deletedAt, at: after), "the same day does not keep it")
        #expect(twoMinutes.daysLeft(deletedAt: deletedAt, at: after) == nil)

        let farLater = Self.at(sameDay, in: berlin, now: deletedAt.addingTimeInterval(365 * 86_400))
        #expect(!Self.rule.isExpired(deletedAt: deletedAt, at: farLater), "the day form reads only the day")
        let threeDays = TrashRetention(.interval(3 * 86_400))
        #expect(threeDays.daysLeft(deletedAt: deletedAt, at: Self.at(sameDay, in: berlin, now: deletedAt)) == 3)
        #expect(
            threeDays.daysLeft(deletedAt: deletedAt, at: Self.at(sameDay, in: berlin, now: .distantPast)) == 3,
            "a future move shows the interval's days, never more")
    }

    /// The system's moment is the instant and its day in the time zone.
    @Test func theSystemMomentIsTheDayOfTheInstant() throws {
        let newYork = try Self.zone("America/New_York")
        // 2026-11-27 03:00 in Berlin is 2026-11-26 21:00 in New York.
        let instant = Date(timeIntervalSince1970: 1_795_744_800)
        let moment = TrashRetention.Moment.system(now: instant, timeZone: newYork)
        #expect(moment.now == instant)
        #expect(moment.today == (try Self.day(2026, 11, 26)))
        #expect(moment.timeZone == newYork)
    }
}
