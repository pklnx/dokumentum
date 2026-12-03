import Foundation

/// When this device first saw a group as it is now (#32, part 3a, #38; plan rev 4, 1.3). Per device, never synced:
/// the settle counts the time on this device's own clock.
public struct DedupeSighting: Hashable, Sendable {
    /// `DedupeFingerprint.canonicalText` of the group, hashed by Core. Any change of a row of the group, a row that
    /// arrives, or a change of the group's plan gives another one, and the settle starts again.
    public var fingerprint: String
    /// When this device first saw the group with this fingerprint, by its own clock.
    public var firstSeen: Date

    public init(fingerprint: String, firstSeen: Date) {
        self.fingerprint = fingerprint
        self.firstSeen = firstSeen
    }
}

/// One group the planner would delete from: its `id` and its current fingerprint.
public struct DedupeSettleGroup: Hashable, Sendable {
    public var id: UUID
    public var fingerprint: String

    public init(id: UUID, fingerprint: String) {
        self.id = id
        self.fingerprint = fingerprint
    }
}

/// What one settle decision says: the groups that may go, the groups that still wait, and the sightings to keep.
public struct DedupeSettlePlan: Hashable, Sendable {
    /// The groups that may be deleted from, in the order they were given. All of a group's deletes go together or not
    /// at all (plan rev 4, section 0).
    public var released: [UUID]
    /// The number of groups that are not released: they wait for the settle length (`.importGate`), or for a mode that
    /// deletes (`.never`, as `TrashPurgePlan.waiting` counts what `.never` keeps). It is a number of **groups**,
    /// `DedupeCounts.settling`.
    public var settling: Int
    /// The sightings to store: the earlier ones that still hold (with their date, also one later than `now`), new ones
    /// from `now`, and none for a group that was not given (it is no longer planned).
    public var sightings: [UUID: DedupeSighting]
}

/// The settle of the dedupe (#32, part 3a, #38; plan rev 4, 1.3 and 2.1): which of the groups the planner would delete
/// from may go now. Pure, like `TrashPurgeRules`: the clock, the sightings, the mode and the gate's import start are
/// inputs; Core keeps the store of the sightings and reads the clock (part 3c).
///
/// A group goes when
/// - the mode allows it: `.noGate` always, at once (a local store whose file never synced); `.importGate` only when the
///   last successful import of this store started **at least the settle length after** this device's first sighting of
///   the group with its current fingerprint; `.never` never.
///
/// **The sighting.** It is per group (`id`), with the fingerprint of the whole group as this device sees it. Another
/// fingerprint replaces it with `now`: the settle starts again. A sighting dated in the future (the clock is behind now,
/// or it was ahead when the sighting was taken) counts as `now` in this run's decision, but the stored sighting keeps its
/// date (the later of the stored and the clamped one): a run while the clock is set back only delays the group and never
/// moves its sighting back, and a sighting taken while the clock was ahead delays it by that amount (pklnx/dokumentum-legacy#363, N3 of the
/// second review of pklnx/dokumentum-legacy#384). A group that is no longer planned is dropped, in one write, as `TrashPurgeRules` drops the
/// sightings of rows it no longer reads.
///
/// **The import start.** One that lies after `now` (it was recorded while the clock ran fast, and the clock was
/// corrected since) does not count at all: clamping it to `now` would open the gate with no import that started after
/// the sighting (the purge's rule, review A, item 1).
///
/// What the settle bounds, and what it leaves open, is in `sync-repair.md` ("The settle").
public enum DedupeSettle {
    /// `groups` are the groups the planner deletes from, `sightings` the stored ones (by group `id`), `settle` the
    /// settle length (seven days; a Debug override sets minutes). Each `id` should be given once; given twice with two
    /// fingerprints, it counts as a changed group (one fingerprint holding both, joined with a line break). A fingerprint
    /// is a hash (SHA-256 in hex, from Core) and holds no line break, so that join is unambiguous.
    public static func plan(
        groups: [DedupeSettleGroup], sightings earlier: [UUID: DedupeSighting], mode: TrashPurgeMode, now: Date,
        lastImportStart: Date?, settle: TimeInterval
    ) -> DedupeSettlePlan {
        var sightings: [UUID: DedupeSighting] = [:]
        var released: [UUID] = []
        var settling = 0
        let importStart = lastImportStart.flatMap { $0 <= now ? $0 : nil }
        // One `id` given twice with two fingerprints is a group that changed while it was read: it gets one fingerprint
        // that holds both, which no stored sighting has, so the settle starts again.
        var ids: [UUID] = []
        var fingerprints: [UUID: [String]] = [:]
        for group in groups {
            if fingerprints[group.id] == nil { ids.append(group.id) }
            if !(fingerprints[group.id] ?? []).contains(group.fingerprint) {
                fingerprints[group.id, default: []].append(group.fingerprint)
            }
        }
        for id in ids {
            let fingerprint = (fingerprints[id] ?? []).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
                .joined(separator: "\n")
            // Only the same fingerprint keeps the first sighting; anything else is a new view of the group.
            let kept = earlier[id].flatMap { $0.fingerprint == fingerprint ? $0.firstSeen : nil }
            let firstSeen = kept.map { min($0, now) } ?? now
            // The later of the stored and the clamped sighting is stored: a run while the clock is behind only delays.
            sightings[id] = DedupeSighting(fingerprint: fingerprint, firstSeen: max(kept ?? firstSeen, firstSeen))
            if mayGo(mode: mode, firstSeen: firstSeen, importStart: importStart, settle: settle) {
                released.append(id)
            } else {
                settling += 1
            }
        }
        return DedupeSettlePlan(released: released, settling: settling, sightings: sightings)
    }

    /// Whether the mode lets a group first seen at `firstSeen` go.
    public static func mayGo(mode: TrashPurgeMode, firstSeen: Date, importStart: Date?, settle: TimeInterval) -> Bool {
        switch mode {
        case .noGate: true
        case .never: false
        case .importGate: importStart.map { $0 >= firstSeen.addingTimeInterval(settle) } ?? false
        }
    }
}
