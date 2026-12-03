import DokumentumKit
import Foundation
import Testing

/// The purge's rule (pklnx/dokumentum-legacy#16, part 1b): the purge time `max(deletedAt, firstSeen) + 30 + 7 days`, the three modes, the
/// import gate with its one-hour margin, the sightings and the next wake.
struct TrashPurgeRulesTests {
    static let start = Date(timeIntervalSinceReferenceDate: 830_000_000)
    static let day: TimeInterval = 86_400
    static let hour: TimeInterval = 3_600
    static let rule = TrashRetention.standard

    static func row(_ index: Int, deletedAt: Date) -> TrashPurgeRow<Int> {
        TrashPurgeRow(key: index, instanceID: uuid(index), deletedAt: deletedAt)
    }

    static func uuid(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
    }

    static func plan(
        _ rows: [TrashPurgeRow<Int>], sightings: [TrashSighting.Key: Date] = [:], now: Date,
        mode: TrashPurgeMode = .noGate, lastImportStart: Date? = nil, retention: TrashRetention = rule
    ) -> TrashPurgePlan<Int> {
        TrashPurgeRules.plan(
            rows: rows, sightings: sightings, now: now, mode: mode, lastImportStart: lastImportStart,
            retention: retention)
    }

    @Test func thePurgeTimeIsThirtySevenDaysAfterTheLaterOfDeletedAtAndFirstSeen() {
        #expect(Self.rule.periodInterval == 30 * Self.day)
        #expect(Self.rule.graceInterval == 7 * Self.day)
        #expect(Self.rule.gateMargin == Self.hour)
        let deletedAt = Self.start
        #expect(Self.rule.purgeTime(deletedAt: deletedAt, firstSeen: deletedAt) == deletedAt + 37 * Self.day)
        // A slow clock wrote `deletedAt` a year ago; this device saw it now.
        #expect(
            Self.rule.purgeTime(deletedAt: deletedAt - 365 * Self.day, firstSeen: deletedAt)
                == deletedAt + 37 * Self.day)
        // A fast clock wrote it in the future: that only delays.
        #expect(
            Self.rule.purgeTime(deletedAt: deletedAt + 3 * Self.day, firstSeen: deletedAt)
                == deletedAt + 40 * Self.day)
    }

    /// Never earlier: one second before the purge time nothing is due, at it the row is.
    @Test func aRowIsDueAtItsPurgeTimeAndNotBefore() {
        let row = Self.row(1, deletedAt: Self.start)
        let seen = [row.sightingKey: Self.start]
        let purgeTime = Self.start + 37 * Self.day
        let before = Self.plan([row], sightings: seen, now: purgeTime - 1)
        #expect(before.due.isEmpty)
        #expect(before.nextWake == purgeTime)
        // Expired on day 30, still kept during the grace.
        #expect(Self.plan([row], sightings: seen, now: Self.start + 36 * Self.day).due.isEmpty)
        let at = Self.plan([row], sightings: seen, now: purgeTime)
        #expect(at.due == [1])
        #expect(at.nextWake == nil)
    }

    /// A row first seen now starts its 37 days now, whatever its `deletedAt` (a fresh install, a slow clock).
    @Test func aNewSightingStartsNowAndAnEarlierOneIsKept() {
        let row = Self.row(1, deletedAt: Self.start - 365 * Self.day)
        let first = Self.plan([row], now: Self.start)
        #expect(first.due.isEmpty, "first seen now: kept 37 days from now")
        #expect(first.sightings == [row.sightingKey: Self.start])
        #expect(first.nextWake == Self.start + 37 * Self.day)

        let later = Self.plan([row], sightings: first.sightings, now: Self.start + 10 * Self.day)
        #expect(later.sightings == [row.sightingKey: Self.start], "the first sighting is kept")
        #expect(Self.plan([row], sightings: first.sightings, now: Self.start + 37 * Self.day).due == [1])
    }

    /// A sighting in the future (the clock was set back) moves to now; sightings of rows no longer read (gone,
    /// restored, trashed again with a new `deletedAt`) are dropped.
    @Test func sightingsArePrunedAndNeverInTheFuture() {
        let kept = Self.row(1, deletedAt: Self.start)
        let gone = Self.row(2, deletedAt: Self.start)
        let retrashed = Self.row(3, deletedAt: Self.start + Self.day)
        let earlier: [TrashSighting.Key: Date] = [
            kept.sightingKey: Self.start + 100 * Self.day, gone.sightingKey: Self.start,
            Self.row(3, deletedAt: Self.start).sightingKey: Self.start,
        ]
        let plan = Self.plan([kept, retrashed], sightings: earlier, now: Self.start + 2 * Self.day)
        #expect(
            plan.sightings == [
                kept.sightingKey: Self.start + 2 * Self.day, retrashed.sightingKey: Self.start + 2 * Self.day,
            ])
    }

    /// `.never` deletes nothing and sets no wake, but keeps the sightings; `.noGate` deletes what is due.
    @Test func theModesDecideWhatGoes() {
        let row = Self.row(1, deletedAt: Self.start)
        let seen = [row.sightingKey: Self.start]
        let now = Self.start + 40 * Self.day
        #expect(Self.plan([row], sightings: seen, now: now, mode: .noGate).due == [1])
        let never = Self.plan([row], sightings: seen, now: now, mode: .never, lastImportStart: now)
        #expect(never.due.isEmpty)
        #expect(never.waiting == 1)
        #expect(never.sightings == seen)
        let notYet = Self.row(2, deletedAt: now)
        #expect(Self.plan([notYet], now: now, mode: .never).nextWake == nil, "no wake: it can never purge")
        #expect(Self.plan([], now: now, mode: .importGate).due.isEmpty)
    }

    /// The gate: no import, a failed one (the scheduler passes none), or one that started before the purge time plus
    /// one hour means no purge. Counter-proof: drop the margin, and the import 30 minutes after purges.
    @Test func theGateNeedsAnImportThatStartedAnHourAfterThePurgeTime() {
        let row = Self.row(1, deletedAt: Self.start)
        let seen = [row.sightingKey: Self.start]
        let purgeTime = Self.start + 37 * Self.day
        let now = purgeTime + 2 * Self.day
        let cases: [(Date?, Bool)] = [
            (nil, false),
            (Self.start, false),
            (purgeTime - Self.hour, false),
            (purgeTime, false),
            (purgeTime + 30 * 60, false),
            (purgeTime + Self.hour - 1, false),
            (purgeTime + Self.hour, true),
            (purgeTime + Self.day, true),
        ]
        for (importStart, purges) in cases {
            let plan = Self.plan([row], sightings: seen, now: now, mode: .importGate, lastImportStart: importStart)
            #expect(plan.due == (purges ? [1] : []), "import started at \(String(describing: importStart))")
            #expect(plan.waiting == (purges ? 0 : 1))
        }
    }

    /// An import start ahead of `now` (recorded while the clock ran fast, then corrected: review A, item 1, and probe
    /// P1c of its delta review) does not count: the gate stays shut at the purge time and after it, while the start is
    /// still ahead. Counter-proofs: drop the filter (the purge-time run purges), or clamp the start to `now` (the run
    /// at P + 2 h purges with no import after P).
    @Test func anImportStartInTheFutureDoesNotOpenTheGate() {
        let row = Self.row(1, deletedAt: Self.start)
        let seen = [row.sightingKey: Self.start]
        let purgeTime = Self.start + 37 * Self.day
        let stored = purgeTime + 10 * Self.day
        for now in [purgeTime, purgeTime + 2 * Self.hour, purgeTime + 5 * Self.day] {
            let plan = Self.plan([row], sightings: seen, now: now, mode: .importGate, lastImportStart: stored)
            #expect(plan.due.isEmpty, "run at \(now.timeIntervalSince(purgeTime) / Self.hour) h after the purge time")
            #expect(plan.waiting == 1)
        }
        // An import start at or before `now` counts as before.
        let real = Self.plan(
            [row], sightings: seen, now: purgeTime + 2 * Self.hour, mode: .importGate,
            lastImportStart: purgeTime + Self.hour)
        #expect(real.due == [1])
    }

    /// The next wake is the earliest purge time ahead, of all rows.
    @Test func theNextWakeIsTheEarliestPurgeTime() {
        let rows = [
            Self.row(1, deletedAt: Self.start + 5 * Self.day), Self.row(2, deletedAt: Self.start + 2 * Self.day),
            Self.row(3, deletedAt: Self.start - 50 * Self.day),
        ]
        let seen = Dictionary(uniqueKeysWithValues: rows.map { ($0.sightingKey, $0.deletedAt) })
        let plan = Self.plan(rows, sightings: seen, now: Self.start)
        #expect(plan.due == [3])
        #expect(plan.nextWake == Self.start + 39 * Self.day)
    }

    /// N8: with the gate, the wake at the purge time purges nothing (no import has started since); the next import
    /// does.
    @Test func withTheGateTheWakeAloneDeletesNothing() throws {
        let row = Self.row(1, deletedAt: Self.start)
        let seen = [row.sightingKey: Self.start]
        let lastImport = Self.start + Self.day
        let beforeWake = Self.plan(
            [row], sightings: seen, now: Self.start + 2 * Self.day, mode: .importGate, lastImportStart: lastImport)
        let wake = try #require(beforeWake.nextWake)
        let atWake = Self.plan([row], sightings: seen, now: wake, mode: .importGate, lastImportStart: lastImport)
        #expect(atWake.due.isEmpty)
        #expect(atWake.nextWake == nil, "nothing ahead; the next import's end runs again")
        let afterImport = Self.plan(
            [row], sightings: seen, now: wake + 2 * Self.hour, mode: .importGate, lastImportStart: wake + Self.hour)
        #expect(afterImport.due == [1])
    }

    /// At most 50 per batch, all of them over several batches, in order.
    @Test func dueRowsComeInBatchesOfFifty() {
        let rows = (0..<120).map { Self.row($0, deletedAt: Self.start) }
        let seen = Dictionary(uniqueKeysWithValues: rows.map { ($0.sightingKey, Self.start) })
        let plan = Self.plan(rows, sightings: seen, now: Self.start + 40 * Self.day)
        #expect(plan.batches.map(\.count) == [50, 50, 20])
        #expect(plan.batches.flatMap { $0 } == Array(0..<120))
        #expect(Self.plan([], now: Self.start).batches.isEmpty)
    }

    /// Copies sharing an `instanceID`, each with its own `deletedAt`, are planned on their own: a due copy never
    /// takes a younger, not-yet-due one with it.
    @Test func copiesArePlannedByTheirOwnKey() {
        let old = TrashPurgeRow(key: 1, instanceID: Self.uuid(9), deletedAt: Self.start)
        let young = TrashPurgeRow(key: 2, instanceID: Self.uuid(9), deletedAt: Self.start + 20 * Self.day)
        let seen = [old.sightingKey: Self.start, young.sightingKey: Self.start + 20 * Self.day]
        let plan = Self.plan([old, young], sightings: seen, now: Self.start + 40 * Self.day)
        #expect(plan.due == [1])
        #expect(plan.nextWake == Self.start + 57 * Self.day)
    }

    /// The Debug override's interval form: expiry, grace and margin of n minutes each (pklnx/dokumentum-legacy#155's T-D with n = 2:
    /// expired after 2 minutes, purge time after 4, the gate needs an import from minute 6).
    @Test func theOverrideScalesThePeriodTheGraceAndTheMargin() {
        let override = TrashRetention.minutes(2)
        #expect(override == TrashRetention(.interval(120)))
        #expect(override.periodInterval == 120)
        #expect(override.graceInterval == 120)
        #expect(override.gateMargin == 120)
        let moment = TrashRetention.Moment.system(now: Self.start + 120, timeZone: TimeZone(identifier: "UTC")!)
        #expect(override.isExpired(deletedAt: Self.start, at: moment))
        let row = Self.row(1, deletedAt: Self.start)
        let seen = [row.sightingKey: Self.start]
        #expect(override.purgeTime(deletedAt: Self.start, firstSeen: Self.start) == Self.start + 240)
        let gate: (Date) -> [Int] = { importStart in
            Self.plan(
                [row], sightings: seen, now: Self.start + 600, mode: .importGate, lastImportStart: importStart,
                retention: override
            ).due
        }
        #expect(gate(Self.start + 359).isEmpty)
        #expect(gate(Self.start + 360) == [1])
    }
}
