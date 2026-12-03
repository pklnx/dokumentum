import Foundation

/// How long a trashed document stays in the Trash (pklnx/dokumentum-legacy#16, part 1a; maintainer decisions Q1 and Q2).
///
/// **Expiry** is what the user sees: from the local calendar day `day(deletedAt) + 30` on, a trashed document is
/// removed from the Trash. It is not listed or counted, it cannot be opened or restored (`DocumentTrash.restore`
/// refuses it), and its file no longer counts as a duplicate, so adding it again imports a new document (Q8). Its data
/// stays in the store, unseen. Part 1b's purge (pklnx/dokumentum-legacy#237, `TrashPurgeRules`) deletes it on day 37 at the earliest (the 7-day
/// grace, Q2), and only on a device whose purge can run: never on a device that does not purge, and on a CloudKit store
/// only after a later import.
///
/// The start is `deletedAt`, written by the device that trashed the document, by its clock. Each device reads it as a
/// day in its own current time zone, so a time-zone change can move the expiry by a day. A `deletedAt` in the future
/// (that device's clock runs ahead) only delays: "days left" is clamped to the period.
///
/// **One rule, two forms.** `period` is a number of calendar days in every Release build (`standard`, 30 days). The
/// Debug-only override in minutes (`-TrashRetentionMinutes`, for pklnx/dokumentum-legacy#155's case T-D; `TrashRetention.minutes`) makes the
/// period an interval: `deletedAt + n`, with a grace and a gate margin of `n` each. Every reader of the expiry (the library's read, the restore cutoff, the importer's
/// duplicate check) goes through `isExpired(deletedAt:at:)`, so the override reaches all of them.
public struct TrashRetention: Hashable, Sendable {
    /// What the period counts.
    public enum Period: Hashable, Sendable {
        /// Calendar days in the device's time zone: expiry on the day `day(deletedAt) + n`.
        case days(Int)
        /// A plain interval in seconds: expiry at the instant `deletedAt + n` (the Debug override of part 1b).
        case interval(TimeInterval)
    }

    /// The instant, the day and the time zone a rule is read at.
    public struct Moment: Hashable, Sendable {
        /// The instant: the interval form compares with it.
        public var now: Date
        /// The local day the app uses (`AppDay` in the app, which `-UITestToday` can fix): the day form compares with
        /// it.
        public var today: DeadlineDay
        /// The time zone in which `deletedAt` is read as a day.
        public var timeZone: TimeZone

        public init(now: Date, today: DeadlineDay, timeZone: TimeZone) {
            self.now = now
            self.today = today
            self.timeZone = timeZone
        }

        /// The system's moment: `now` and its day in `timeZone`.
        public static func system(now: Date = Date(), timeZone: TimeZone = .current) -> Moment {
            Moment(now: now, today: TrashRetention.day(of: now, in: timeZone), timeZone: timeZone)
        }
    }

    /// Days a document stays in the Trash (Q1: fixed, no setting).
    public static let days = 30
    /// Days between expiry and the earliest purge (Q2), so a restore made offline on the other device is not lost.
    /// Part 1b's purge reads it.
    public static let graceDays = 7
    /// On a CloudKit store, the purge waits for an import that started at least this long after the purge time
    /// (plan of pklnx/dokumentum-legacy#16, N2). Part 1b's purge reads it.
    public static let importGateMargin: TimeInterval = 3_600
    /// The most documents one save of the purge deletes. Part 1b's purge reads it.
    public static let purgeBatchSize = 50

    /// The rule of every Release build: 30 calendar days.
    public static let standard = TrashRetention(.days(days))

    public let period: Period

    public init(_ period: Period) {
        self.period = period
    }

    /// Whether a document trashed at `deletedAt` has left the Trash at `moment`. **The one test of expiry**: the
    /// library's read, the restore cutoff and the importer all ask this.
    public func isExpired(deletedAt: Date, at moment: Moment) -> Bool {
        switch period {
        case .days:
            guard let expiry = expiryDay(deletedAt: deletedAt, timeZone: moment.timeZone) else { return false }
            return moment.today >= expiry
        case .interval(let interval):
            return moment.now >= deletedAt.addingTimeInterval(interval)
        }
    }

    /// The days left until expiry, for "N days left" (part 2): the period right after the move, 1 on the last day,
    /// never more than the period (a `deletedAt` in the future) and `nil` once expired. For the interval form, the
    /// started days of what is left, from 1 up to the started days of the interval.
    public func daysLeft(deletedAt: Date, at moment: Moment) -> Int? {
        guard !isExpired(deletedAt: deletedAt, at: moment) else { return nil }
        switch period {
        case .days(let days):
            guard let expiry = expiryDay(deletedAt: deletedAt, timeZone: moment.timeZone) else { return days }
            return min(max(moment.today.days(until: expiry), 1), max(days, 1))
        case .interval(let interval):
            let left = deletedAt.addingTimeInterval(interval).timeIntervalSince(moment.now)
            let most = max(Int((interval / 86_400).rounded(.up)), 1)
            return min(max(Int((left / 86_400).rounded(.up)), 1), most)
        }
    }

    /// The local day on which a document trashed at `deletedAt` leaves the Trash: `day(deletedAt) + n` in
    /// `timeZone`. `nil` for the interval form, which has no day, and past the last day there is.
    public func expiryDay(deletedAt: Date, timeZone: TimeZone) -> DeadlineDay? {
        guard case .days(let days) = period else { return nil }
        return Self.day(of: deletedAt, in: timeZone).adding(days: days)
    }

    /// The day of `instant` in `timeZone`. An instant outside the years 1000–9999 reads as the first or the last day
    /// there is, as `AppDay` reads such a clock: a `deletedAt` far in the past has expired, one far in the future has
    /// not.
    static func day(of instant: Date, in timeZone: TimeZone) -> DeadlineDay {
        if let day = DeadlineDay.today(in: timeZone, now: instant) { return day }
        return instant < Date(timeIntervalSince1970: 0)
            ? DeadlineDay(year: DeadlineDay.years.lowerBound, month: 1, day: 1)!
            : DeadlineDay(year: DeadlineDay.years.upperBound, month: 12, day: 31)!
    }
}
