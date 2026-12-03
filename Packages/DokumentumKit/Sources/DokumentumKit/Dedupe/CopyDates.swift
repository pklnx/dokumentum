import Foundation

/// The dates a write stores on a document that can have copies (#32, part 1b-W, pklnx/dokumentum-legacy#339): whole milliseconds, and the
/// clock rule. Two functions, both pure.
///
/// **Whole milliseconds (`wholeMilliseconds`).** `CopyOrder.pick` compares `modifiedAt` in whole milliseconds, and the
/// archive writes them. A date that already is a whole millisecond survives the CloudKit mirroring under every rounding
/// (to nearest, keeping the value, truncating), so two devices read the same date back and pick the same copy. The
/// plain value `Date(timeIntervalSince1970: Double(ms) / 1000)` does not: `Date` stores the **reference-date** value,
/// and truncating that one loses a millisecond for about a quarter of all dates (measured on pklnx/dokumentum-legacy#339's delta review,
/// 200,000 random dates). So the result is the value at or just above the millisecond, **in exact arithmetic**: the
/// plain value when its stored reference-date value is not below the millisecond, otherwise the nearest values above
/// it (under a microsecond up). A check in `Double` arithmetic would miss a value that lies below the millisecond
/// by under 60 ns and whose rounded product shows the millisecond; `fma` has the exact sign.
/// The archive's date (`ArchiveDate.date(from:)`) is built by the same function, so an original and its importer copy
/// carry the same bits.
///
/// **The clock rule (`writeDate`).** A write on a document with copies sets `modifiedAt` to the later of `now` and
/// the latest copy's `modifiedAt` plus 1 ms, so a device whose clock is behind another's still makes its write the
/// pick. It is closed only when the writing device holds every copy at that moment.
public enum CopyDates {
    /// `date` in whole milliseconds, as a `Date` at or just above that millisecond (see the type). The
    /// millisecond is `SavedViewOrder.milliseconds` (rounded down, with the 1 µs rule), so the function is idempotent
    /// and `SavedViewOrder.milliseconds` of the result is the same millisecond.
    public static func wholeMilliseconds(_ date: Date) -> Date {
        self.date(milliseconds: SavedViewOrder.milliseconds(date))
    }

    /// The date for a whole millisecond since 1970: the value `wholeMilliseconds` describes.
    public static func date(milliseconds: Int64) -> Date {
        let plain = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        // The same millisecond counted from the reference date (2001-01-01), which is what `Date` stores. Beyond 2^53
        // milliseconds a `Double` cannot hold the count exactly, and no device clock reaches there.
        let (target, overflow) = milliseconds.subtractingReportingOverflow(referenceDateOffset)
        guard !overflow, target.magnitude < exactLimit else { return plain }
        var seconds = plain.timeIntervalSinceReferenceDate
        // Exact arithmetic, not the rounded product: `fma` has the exact sign of `seconds * 1000 - target`, so a value
        // that the rounded product shows as the millisecond but that lies below it (by under 60 ns, for a quarter of
        // today's dates) steps up too (the review of pklnx/dokumentum-legacy#346, N1). The conversion from the 1970 value errs by up to half a
        // step of that value, which is several steps of the reference-date value for dates before 2018 and 2005: the
        // deficit is added at once, and one or two single steps finish it.
        let deficit = fma(seconds, 1_000, -Double(target))
        if deficit < 0 {
            seconds += -deficit / 1_000
            for _ in 0..<8 where fma(seconds, 1_000, -Double(target)) < 0 { seconds = seconds.nextUp }
        }
        return seconds == plain.timeIntervalSinceReferenceDate ? plain : Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// What a write on a document with copies stores as `modifiedAt`: the later of `now` and `latestCopy` plus 1 ms,
    /// in whole milliseconds. `latestCopy` is the latest `modifiedAt` among **all** copies, the written one included;
    /// `nil` for a document without copies, which gets `now`. With a sane clock (`now` at least 1 ms after every copy)
    /// the result is exactly `wholeMilliseconds(now)`. The 1 ms never traps: a damaged date clamps to the largest
    /// millisecond (`SavedViewOrder.milliseconds`), and the sum saturates there.
    public static func writeDate(now: Date, latestCopy: Date?) -> Date {
        let current = SavedViewOrder.milliseconds(now)
        guard let latestCopy else { return date(milliseconds: current) }
        let (next, overflow) = SavedViewOrder.milliseconds(latestCopy).addingReportingOverflow(1)
        return date(milliseconds: max(current, overflow ? Int64.max : next))
    }

    /// 2001-01-01 in milliseconds since 1970.
    private static let referenceDateOffset: Int64 = 978_307_200_000

    /// The largest count of milliseconds a `Double` holds exactly.
    private static let exactLimit: UInt64 = 1 << 53
}
