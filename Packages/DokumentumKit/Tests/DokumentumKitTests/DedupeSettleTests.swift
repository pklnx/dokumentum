import DokumentumKit
import Foundation
import Testing

/// The settle's rule (#32, part 3a, #38; plan rev 4, 1.3 and 4.1): the first sighting holds, an import that started the
/// settle length later releases, a new fingerprint restarts, a sighting in the future keeps its date, and the three
/// modes.
struct DedupeSettleTests {
    static let start = Date(timeIntervalSinceReferenceDate: 830_000_000)
    static let day: TimeInterval = 86_400
    static let settle = 7 * day

    static func group(_ index: Int, _ fingerprint: String = "a") -> DedupeSettleGroup {
        DedupeSettleGroup(id: uuid(index), fingerprint: fingerprint)
    }

    static func plan(
        _ groups: [DedupeSettleGroup], sightings: [UUID: DedupeSighting] = [:], mode: TrashPurgeMode = .importGate,
        now: Date, lastImportStart: Date? = nil, settle: TimeInterval = settle
    ) -> DedupeSettlePlan {
        DedupeSettle.plan(
            groups: groups, sightings: sightings, mode: mode, now: now, lastImportStart: lastImportStart,
            settle: settle)
    }

    static func seen(_ fingerprint: String = "a", at date: Date) -> DedupeSighting {
        DedupeSighting(fingerprint: fingerprint, firstSeen: date)
    }

    /// The first sighting holds, even with an import that started at this very moment: the import has to start the
    /// settle length after the sighting. The sighting is stored from `now`.
    @Test func theFirstSightingHolds() {
        let now = Self.start
        let result = Self.plan([Self.group(1)], now: now, lastImportStart: now)
        #expect(result.released.isEmpty)
        #expect(result.settling == 1)
        #expect(result.sightings == [uuid(1): Self.seen(at: now)])
    }

    /// An import that started the settle length after the first sighting releases; one second earlier holds. Another
    /// import that started before the settle ended does not count when the clock has moved on since.
    @Test func anImportThatStartedTheSettleLengthLaterReleases() {
        let sightings = [uuid(1): Self.seen(at: Self.start)]
        let now = Self.start + 10 * Self.day
        let exact = Self.plan(
            [Self.group(1)], sightings: sightings, now: now, lastImportStart: Self.start + Self.settle)
        #expect(exact.released == [uuid(1)])
        #expect(exact.settling == 0)
        let early = Self.plan(
            [Self.group(1)], sightings: sightings, now: now, lastImportStart: Self.start + Self.settle - 1)
        #expect(early.released.isEmpty)
        #expect(early.settling == 1)
        // The clock is past the settle, but no import started after it: the sighting's time alone opens nothing.
        let sameClock = Self.plan(
            [Self.group(1)], sightings: sightings, now: now, lastImportStart: Self.start + Self.day)
        #expect(sameClock.released.isEmpty)
        // No import of this store yet.
        #expect(Self.plan([Self.group(1)], sightings: sightings, now: now, lastImportStart: nil).released.isEmpty)
    }

    /// A change of the group (another fingerprint) replaces the sighting with `now`, so the settle starts again and an
    /// import that would have released the old sighting does not.
    @Test func aNewFingerprintRestarts() {
        let sightings = [uuid(1): Self.seen("a", at: Self.start)]
        let now = Self.start + 8 * Self.day
        let importStart = Self.start + 7 * Self.day
        #expect(
            Self.plan([Self.group(1, "a")], sightings: sightings, now: now, lastImportStart: importStart).released
                == [uuid(1)])
        let changed = Self.plan([Self.group(1, "b")], sightings: sightings, now: now, lastImportStart: importStart)
        #expect(changed.released.isEmpty)
        #expect(changed.sightings == [uuid(1): Self.seen("b", at: now)])
        // It is the same rule for the next run: the new sighting counts from `now`.
        let later = Self.plan(
            [Self.group(1, "b")], sightings: changed.sightings, now: now + 9 * Self.day,
            lastImportStart: now + Self.settle)
        #expect(later.released == [uuid(1)])
        #expect(later.sightings == changed.sightings)
    }

    /// A sighting dated in the future (the clock is set back now, or was ahead when it was taken) holds the group in
    /// this run and is stored with its own date, the later of the stored and the clamped one (pklnx/dokumentum-legacy#363, N3 of the second
    /// review of pklnx/dokumentum-legacy#384): a set-back only delays. The next run releases only after the settle length from the stored
    /// date. *Counter-proof:* storing the clamped date (`now`) fails the stored sighting and releases at the first
    /// later import.
    @Test func aSightingInTheFutureKeepsItsDate() {
        let now = Self.start
        let ahead = now + 3 * Self.day
        let sightings = [uuid(1): Self.seen(at: ahead)]
        let first = Self.plan([Self.group(1)], sightings: sightings, now: now, lastImportStart: now)
        #expect(first.released.isEmpty)
        #expect(first.settling == 1)
        #expect(first.sightings == [uuid(1): Self.seen(at: ahead)])
        let next = now + 2 * Self.settle
        let early = Self.plan(
            [Self.group(1)], sightings: first.sightings, now: next, lastImportStart: now + Self.settle)
        #expect(early.released.isEmpty, "the settle counted from the clamped date")
        let released = Self.plan(
            [Self.group(1)], sightings: first.sightings, now: next, lastImportStart: ahead + Self.settle)
        #expect(released.released == [uuid(1)])
        // A new fingerprint is a new sighting from `now`, whatever date the old one had.
        let changed = Self.plan([Self.group(1, "b")], sightings: sightings, now: now)
        #expect(changed.sightings == [uuid(1): Self.seen("b", at: now)])
    }

    /// An import start later than `now` (recorded while the clock ran fast) does not count at all: it is not clamped to
    /// `now` either, which would open the gate with no import that started after the sighting.
    @Test func anImportStartLaterThanNowDoesNotCount() {
        let sightings = [uuid(1): Self.seen(at: Self.start)]
        let now = Self.start + 8 * Self.day
        let ahead = Self.plan([Self.group(1)], sightings: sightings, now: now, lastImportStart: now + 3_600)
        #expect(ahead.released.isEmpty)
        #expect(ahead.settling == 1)
        // The same start at `now` counts: it is an import that started at least the settle length after the sighting.
        #expect(
            Self.plan([Self.group(1)], sightings: sightings, now: now, lastImportStart: now).released == [uuid(1)])
    }

    /// `.noGate` (a local store) releases at once, with no sighting before; `.never` never, whatever the sightings and
    /// the imports. Both keep the sightings up to date, as the purge does.
    @Test func noGateReleasesAtOnceAndNeverNever() {
        let now = Self.start + 20 * Self.day
        let old = [uuid(1): Self.seen(at: Self.start)]
        let importStart = now - Self.day
        let noGate = Self.plan([Self.group(1), Self.group(2)], mode: .noGate, now: now)
        #expect(noGate.released == [uuid(1), uuid(2)])
        #expect(noGate.settling == 0)
        #expect(noGate.sightings.keys.sorted { $0.uuidString < $1.uuidString } == [uuid(1), uuid(2)])
        let never = Self.plan(
            [Self.group(1), Self.group(2)], sightings: old, mode: .never, now: now, lastImportStart: importStart)
        #expect(never.released.isEmpty)
        // As `TrashPurgePlan.waiting` counts what `.never` keeps, the groups that wait are counted.
        #expect(never.settling == 2)
        #expect(never.sightings[uuid(1)] == Self.seen(at: Self.start))
        #expect(never.sightings[uuid(2)] == Self.seen(at: now))
    }

    /// A group that is no longer planned is dropped from the sightings, in the same write; one that is still planned
    /// stays. Counts are of groups, released ones in the order they were given.
    @Test func groupsThatAreNoLongerPlannedAreDropped() {
        let now = Self.start + 8 * Self.day
        let sightings = [
            uuid(1): Self.seen(at: Self.start), uuid(2): Self.seen(at: Self.start), uuid(3): Self.seen(at: now),
        ]
        let result = Self.plan(
            [Self.group(3), Self.group(1)], sightings: sightings, now: now, lastImportStart: Self.start + Self.settle)
        #expect(Set(result.sightings.keys) == [uuid(1), uuid(3)])
        #expect(result.released == [uuid(1)])
        #expect(result.settling == 1)
        #expect(Self.plan([], sightings: sightings, now: now).sightings.isEmpty)
    }

    /// Groups are judged one by one: a group released does not release a group that changed, and a group is counted once
    /// when it is given twice.
    @Test func everyGroupHasItsOwnSighting() {
        let now = Self.start + 8 * Self.day
        let sightings = [uuid(1): Self.seen(at: Self.start), uuid(2): Self.seen("a", at: Self.start)]
        let result = Self.plan(
            [Self.group(1), Self.group(2, "changed"), Self.group(1)], sightings: sightings, now: now,
            lastImportStart: Self.start + Self.settle)
        #expect(result.released == [uuid(1)])
        #expect(result.settling == 1)
        #expect(result.sightings[uuid(2)] == Self.seen("changed", at: now))
    }

    /// One `id` given twice with two fingerprints is a group that changed: it restarts, whatever order they come in, and
    /// the stored sighting holds both fingerprints. Given twice with one fingerprint, it is one group.
    @Test func oneIdWithTwoFingerprintsRestarts() {
        let sightings = [uuid(1): Self.seen("a", at: Self.start)]
        let now = Self.start + 8 * Self.day
        let importStart = Self.start + Self.settle
        let twice = Self.plan(
            [Self.group(1, "a"), Self.group(1, "b")], sightings: sightings, now: now, lastImportStart: importStart)
        #expect(twice.released.isEmpty)
        #expect(twice.settling == 1)
        let reversed = Self.plan(
            [Self.group(1, "b"), Self.group(1, "a")], sightings: sightings, now: now, lastImportStart: importStart)
        #expect(reversed == twice)
        #expect(twice.sightings == [uuid(1): Self.seen("a\nb", at: now)])
    }

    /// The settle length is an input: a Debug override of minutes releases after minutes.
    @Test func theSettleLengthIsAnInput() {
        let sightings = [uuid(1): Self.seen(at: Self.start)]
        let now = Self.start + 3_600
        #expect(
            Self.plan(
                [Self.group(1)], sightings: sightings, now: now, lastImportStart: Self.start + 600, settle: 600
            )
            .released == [uuid(1)])
        #expect(
            Self.plan(
                [Self.group(1)], sightings: sightings, now: now, lastImportStart: Self.start + 599, settle: 600
            )
            .released.isEmpty)
    }
}
