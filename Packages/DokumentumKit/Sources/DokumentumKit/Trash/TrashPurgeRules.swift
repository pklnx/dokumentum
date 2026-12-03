import Foundation

/// Whether, and with which condition, a launch's purge may delete (pklnx/dokumentum-legacy#16, part 1b; plan §2, B1 and N4). Core decides it
/// once per launch from the store choice and the store that opened (`TrashPurgeMode.decide` in DokumentumCore); a test
/// run, an in-memory store and every `-UITest*` launch start no purge at all.
public enum TrashPurgeMode: String, Hashable, Sendable, CaseIterable {
    /// A local store whose file never synced (choice `.local`): due documents are deleted with no further condition.
    case noGate
    /// A CloudKit store: a due document is deleted only after a later successful import of this store
    /// (`TrashRetention.gateMargin` after its purge time).
    case importGate
    /// A CloudKit choice whose store opened locally (the mirroring did not open, so the synced file is open
    /// without it): nothing is deleted; the sightings are kept up to date.
    case never
}

/// When this device first saw a trashed document with this `deletedAt` (plan §1, "Why `firstSeen`"): per device,
/// never synced, so a document whose `deletedAt` a slow clock wrote is still kept 37 days of this device's time.
public struct TrashSighting: Hashable, Sendable {
    /// A sighting is per document and `deletedAt`: a restore and a new move start a new one, and copies sharing an
    /// `instanceID` with their own `deletedAt` have their own.
    public struct Key: Hashable, Sendable {
        public var instanceID: UUID
        public var deletedAt: Date

        public init(instanceID: UUID, deletedAt: Date) {
            self.instanceID = instanceID
            self.deletedAt = deletedAt
        }
    }

    public var key: Key
    /// When this device first saw it, by its own clock.
    public var firstSeen: Date

    public init(key: Key, firstSeen: Date) {
        self.key = key
        self.firstSeen = firstSeen
    }
}

/// One trashed document as the purge plans it. `Key` is opaque to Kit: Core passes the record's
/// `persistentModelID`, so a plan, its re-check and its delete meet the same record, also among copies sharing an
/// `instanceID` (B2).
public struct TrashPurgeRow<Key: Hashable & Sendable>: Hashable, Sendable {
    public var key: Key
    public var instanceID: UUID
    public var deletedAt: Date

    public init(key: Key, instanceID: UUID, deletedAt: Date) {
        self.key = key
        self.instanceID = instanceID
        self.deletedAt = deletedAt
    }

    public var sightingKey: TrashSighting.Key { TrashSighting.Key(instanceID: instanceID, deletedAt: deletedAt) }
}

/// What one purge run does: the rows to delete, in batches, the sightings to keep, and when to look again.
public struct TrashPurgePlan<Key: Hashable & Sendable>: Sendable {
    /// The rows that are due, in the order they were read.
    public var due: [Key]
    /// The sightings of every row read: earlier ones kept, new ones from `now`, those of rows no longer read dropped.
    public var sightings: [TrashSighting.Key: Date]
    /// The earliest purge time still ahead, for the wake timer; `nil` when there is none, and always for `.never`.
    public var nextWake: Date?
    /// Rows past their purge time that wait for a later import (`.importGate`), or that `.never` keeps.
    public var waiting: Int

    /// `due` in batches of `TrashRetention.purgeBatchSize`: one save each.
    public var batches: [[Key]] {
        stride(from: 0, to: due.count, by: TrashRetention.purgeBatchSize).map {
            Array(due[$0..<min($0 + TrashRetention.purgeBatchSize, due.count)])
        }
    }
}

extension TrashRetention {
    /// The period as an interval: `days` × 24 h, or the override's interval.
    public var periodInterval: TimeInterval {
        switch period {
        case .days(let days): TimeInterval(days) * 86_400
        case .interval(let interval): interval
        }
    }

    /// The time between expiry and the earliest purge (Q2): 7 × 24 h, or the override's interval.
    public var graceInterval: TimeInterval {
        switch period {
        case .days: TimeInterval(Self.graceDays) * 86_400
        case .interval(let interval): interval
        }
    }

    /// How long after a document's purge time an import must have started to open the gate (N2): one hour, or the
    /// override's interval, so pklnx/dokumentum-legacy#155's T-D runs in minutes.
    public var gateMargin: TimeInterval {
        switch period {
        case .days: Self.importGateMargin
        case .interval(let interval): interval
        }
    }

    /// When a document trashed at `deletedAt`, first seen on this device at `firstSeen`, may be purged:
    /// `max(deletedAt, firstSeen) + 30 days + 7 days` (or twice the override's interval), by this device's clock.
    public func purgeTime(deletedAt: Date, firstSeen: Date) -> Date {
        max(deletedAt, firstSeen).addingTimeInterval(periodInterval + graceInterval)
    }

    /// The Debug override `-TrashRetentionMinutes <n>` (pklnx/dokumentum-legacy#155's case T-D): expiry, grace and margin of `n` minutes
    /// each. Only the app's Debug builds create it.
    public static func minutes(_ minutes: Double) -> TrashRetention {
        TrashRetention(.interval(minutes * 60))
    }
}

/// The purge's decision (pklnx/dokumentum-legacy#16, part 1b; plan §1 and §2), pure: the clock, the sightings, the mode and the gate's import
/// start are inputs. A row is due when
/// - its purge time (`TrashRetention.purgeTime(deletedAt:firstSeen:)`) has passed by `now`, and
/// - the mode allows it: `.noGate` always; `.importGate` only when the last successful import of this store started
///   at least `gateMargin` after the purge time; `.never` never.
public enum TrashPurgeRules {
    public static func plan<Key>(
        rows: [TrashPurgeRow<Key>], sightings earlier: [TrashSighting.Key: Date], now: Date, mode: TrashPurgeMode,
        lastImportStart: Date?, retention: TrashRetention
    ) -> TrashPurgePlan<Key> {
        var sightings: [TrashSighting.Key: Date] = [:]
        var due: [Key] = []
        var nextWake: Date?
        var waiting = 0
        // An import start ahead of `now` (it was recorded while the clock ran fast, and the clock was corrected since)
        // does not count at all: the gate waits for an import that really started after the purge time (review A,
        // item 1, and its delta review: clamping it to `now` would open the gate an hour later with no import).
        let importStart = lastImportStart.flatMap { $0 <= now ? $0 : nil }
        for row in rows {
            let key = row.sightingKey
            // A sighting in the future (the clock was set back) moves to `now`, so it never delays beyond the rule.
            let firstSeen = sightings[key] ?? earlier[key].map { min($0, now) } ?? now
            sightings[key] = firstSeen
            let purgeTime = retention.purgeTime(deletedAt: row.deletedAt, firstSeen: firstSeen)
            guard purgeTime <= now else {
                if mode != .never { nextWake = min(nextWake ?? purgeTime, purgeTime) }
                continue
            }
            if gateOpens(mode: mode, purgeTime: purgeTime, lastImportStart: importStart, retention: retention) {
                due.append(row.key)
            } else {
                waiting += 1
            }
        }
        return TrashPurgePlan(due: due, sightings: sightings, nextWake: nextWake, waiting: waiting)
    }

    /// Whether the mode lets a document whose purge time has passed go.
    public static func gateOpens(
        mode: TrashPurgeMode, purgeTime: Date, lastImportStart: Date?, retention: TrashRetention
    ) -> Bool {
        switch mode {
        case .noGate: true
        case .never: false
        case .importGate:
            lastImportStart.map { $0 >= purgeTime.addingTimeInterval(retention.gateMargin) } ?? false
        }
    }
}
